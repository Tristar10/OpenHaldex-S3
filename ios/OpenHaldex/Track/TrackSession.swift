import Foundation
import SwiftUI

/// A day at the track: listens to the GPS and the car, notices runs by itself,
/// works the camera, saves every run and asks the coach about it.
@MainActor
final class TrackSession: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var onCourse = false
    /// Runs on the current course, oldest first.
    @Published private(set) var runs: [SavedRun] = []
    @Published private(set) var course: Course?
    @Published private(set) var report: CoachReport?
    /// The quickest line the model finds for all runs of this course, and the selected run next to it.
    @Published private(set) var ideal: IdealLine?
    @Published private(set) var follow: IdealLine.Follow?
    private var idealFor: [String]?
    @Published private(set) var thinking = false
    @Published var selected: String?
    @Published private(set) var message: String?
    /// Showing made-up runs; nothing is saved.
    @Published private(set) var example = false
    @Published private(set) var carRate = 0
    @Published private(set) var carConnected = false
    /// TT-Engine passes on OpenHaldex's packets: brake, steering, wheel speeds, pedal. Without them a run has only engine data.
    @Published private(set) var haldexData = false
    private var carSays = ""
    @AppStorage("trackAutoCamera") var autoCamera = true
    /// Since when the car stands still.
    private var standing: Double?
    /// Get the camera's full files too, after the small copies.
    @AppStorage("trackFullVideo") var fullQuality = true
    /// Go dark while nobody touches the phone during a session.
    @AppStorage("trackDark") var darkens = true
    @Published private(set) var dark = false
    @Published private(set) var heat = PhoneHeat.cool
    @Published private(set) var charging = false
    private var lastTouch = Date()
    private var readUntil = Date.distantPast
    private var touches: TouchWatch?
    /// Let the camera sleep between runs, once the test page has shown that it can be woken.
    @AppStorage("trackCameraSleep") var cameraSleeps = true
    /// Ask Claude about the video of each new run, once there is an API key.
    @AppStorage("trackAskAfterRun") var askAfterRun = true
    /// The run Claude is looking at, and why the last try failed.
    @Published private(set) var asking: String?
    @Published private(set) var askProblem: (run: String, text: String)?
    /// Off until asked for: the rules on cues during a run are not clear.
    @AppStorage("trackCues") private(set) var cuesOn = false
    /// From the last run, whichever run is on screen.
    @Published private(set) var cuePlan: CuePlan?
    @Published private(set) var cuesMuted: Set<String> = []
    @Published private(set) var cueShown: CueAction?

    let gps = GpsLink()
    let camera = OsmoLink()
    let clips = ClipFetcher()
    let live = LiveFeed()
    /// The live page covers the app during a session, until someone wants to see the runs.
    @Published var liveShown = true
    private(set) lazy var walk = WalkSession(gps: gps) { [weak self] in self?.use($0, $1) }
    /// The connection test is using the camera.
    var cameraLent = false

    private let sound = CuePlayer()
    private var tracker: CueTracker?
    private var cuesGiven: [Cue] = []
    private var cueOff: Task<Void, Never>?
    private(set) weak var engine: EngineLink?
    private var detector = RunDetector()
    /// Looks for the first run without the walked lines, in case they are off.
    private var scout: RunDetector?
    /// The receiver has moved faster than on foot.
    private var inCar = false
    private var sync = ClockSync()
    private var car: [CarChannel: SavedRun.Car] = [:]
    private var carSeen: [UInt32: Double] = [:]
    private var carCount = 0
    private var cameraByUs = false
    /// Seconds the camera hasn't been recording although we asked.
    private var cameraSilent = 0
    /// At staging or on course: the camera should be recording now.
    @Published private(set) var filming = false
    private var cameraStart: Double?
    private var cameraStop: Double?
    /// Sending the camera to sleep, or waking it.
    private var cameraRest: Task<Void, Never>?
    /// The run after which the camera slept last. Once per run is enough.
    private var restedAfter: String?
    private var sleptSince = Date.distantPast
    private var wantAwake = false
    /// The board went to sleep with the ignition. When it is back, the car is about to drive.
    private var boardLeft = false
    private var newest: GPSFix?
    private var raw: FileHandle?
    private var rawBuffer = ""
    private var ticker: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?

    func attach(engine: EngineLink) {
        self.engine = engine
        gps.onFix = { [weak self] f, at in
            self?.walk.received(f)
            self?.received(f, at: at)
        }
        engine.onCarPacket = { [weak self] p, at in self?.received(p, at: at) }
        load()
    }

    // MARK: Session

    func start() {
        guard !active else { return }
        if example { endExample() }
        clips.cancel()
        walk.cancel()
        load()
        active = true
        inCar = false
        scout = course?.walk != nil && runs.isEmpty ? RunDetector() : nil
        message = nil
        detector = RunDetector(course: course)
        detector.staging = lastStaging
        live.reset(course, runs: runs)
        liveShown = true
        sync = ClockSync()
        car = [:]
        cameraStart = nil
        cameraStop = nil
        openRaw()
        newest = nil
        carSays = ""
        // Everything that happens goes into the session's log, so that it can say later why something is missing.
        LinkLog.shared.forward { [weak self] t, text in Task { @MainActor in self?.note(t, text) } }
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        LinkLog.shared.add("session", "start, app \(v), course \(course?.id ?? "none"), \(runs.count) runs, camera \(autoCamera ? "on" : "off")")
        // Asleep since an earlier session.
        wantAwake = camera.asleep
        gps.start()
        if autoCamera { camera.start() }
        if cuesOn { sound.prepare() }
        engine?.setFastData(true)
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        lastTouch = Date()
        waitingFull = []
        touches = TouchWatch.attach { [weak self] in self?.touched() }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    func stop() {
        guard active else { return }
        active = false
        onCourse = false
        filming = false
        endCues()
        sound.stop()
        ticker?.cancel()
        cameraRest?.cancel()
        if cameraByUs { camera.record(false); cameraByUs = false }
        engine?.setFastData(false)
        gps.stop()
        note(Date().timeIntervalSince1970, "session: end")
        LinkLog.shared.forward(nil)
        // Leave the camera a moment to get the stop command.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self?.active == false, self?.cameraLent == false { self?.camera.stop() }
        }
        flushRaw()
        try? raw?.close()
        raw = nil
        touches?.detach()
        touches = nil
        dark = false
        UIDevice.current.isBatteryMonitoringEnabled = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Someone looks at the phone.
    func touched() {
        lastTouch = Date()
        if dark { dark = false }
    }

    /// Dark when nobody has touched it for a while, but never while the sign says whether the camera records.
    private func rest() {
        let now = PhoneHeat(rawValue: ProcessInfo.processInfo.thermalState.rawValue) ?? .cool
        if heat != now { heat = now; LinkLog.shared.add("phone", "\(now)") }
        let power = [.charging, .full].contains(UIDevice.current.batteryState)
        if charging != power { charging = power }
        if filming, !onCourse { touched() }
        if liveShown, live.busy { touched() }
        let idle = darkens && Date().timeIntervalSince(lastTouch) > heat.darkAfter && Date() > readUntil
        if dark != idle { dark = idle }
        // The full files that had to wait, newest first, while the car stands in grid.
        guard fullQuality, heat < .hot, let id = waitingFull.last, camera.state == .ready, !filming, canGetClips,
              let f = newest, let s = standing, f.time - s > 20 else { return }
        waitingFull.removeLast()
        getFullVideo(id)
    }
    /// Runs whose full file was left for later because the phone was hot.
    private var waitingFull: [String] = []

    func setAutoCamera(_ on: Bool) {
        autoCamera = on
        guard active else { return }
        on ? camera.start() : camera.stop()
    }

    private func tick() {
        carRate = carCount
        carConnected = engine?.state == .ready
        carCount = 0
        sayCar()
        flushRaw()
        live.tick()
        // RaceChrono clears the board's list when it connects; ask again for what went missing.
        let now = Date().timeIntervalSince1970
        let missing = CarPacket.pids.filter { now - (carSeen[$0] ?? 0) > 3 }
        if !missing.isEmpty { engine?.requestFastData(missing) }
        // Refused, or the connection dropped: let the next position ask again.
        cameraSilent = cameraByUs && camera.state == .ready && !camera.recording ? cameraSilent + 1 : 0
        if cameraSilent >= 6 { cameraByUs = false; cameraSilent = 0 }
        rest()
        restCamera()
    }

    /// Which car data comes in, when that changes.
    private func sayCar() {
        let now = Date().timeIntervalSince1970
        func fresh(_ p: UInt32) -> Bool { now - (carSeen[p] ?? 0) < 3 }
        let haldex = fresh(0xFFFF0001)
        if haldexData != haldex { haldexData = haldex }
        let says = !carConnected ? "TT-Engine not connected" : haldex ? "data from TT-Engine and OpenHaldex"
            : fresh(0xFFFF0005) ? "engine data only, nothing from OpenHaldex" : "TT-Engine connected, no data"
        if says != carSays { carSays = says; LinkLog.shared.add("car", says) }
    }
    /// An event line: E, time on the GPS clock, what happened.
    private func note(_ t: Double, _ text: String) {
        guard raw != nil else { return }
        rawBuffer += String(format: "E,%.3f,", sync.gpsTime(arrival: t) ?? t) + text.replacingOccurrences(of: "\n", with: " ") + "\n"
    }

    /// Sleep after a run's clips are here, awake again as soon as the car moves. Only with a way to
    /// wake it that worked in the test: a camera that stays asleep misses the next run.
    private func restCamera() {
        guard autoCamera, !cameraLent, cameraRest == nil, let way = OsmoWaker.proven else { return }
        let reachable = way == .phone || engine?.apiReady == true
        if camera.asleep {
            // DJI: a camera can't be woken after more than 30 minutes. Then it may sleep again.
            if -sleptSince.timeIntervalSinceNow > 25 * 60 { wantAwake = true; restedAfter = nil }
            if filming || onCourse || !cameraSleeps { wantAwake = true }
            // Without the board only a tap wakes it, and the phone has to notice that.
            if !reachable { boardLeft = true; camera.start() } else if boardLeft { boardLeft = false; wantAwake = true }
            guard wantAwake else { return }
            guard reachable else {
                message = Self.needsBoard
                return
            }
            cameraRest = Task { [weak self] in
                guard let self else { return }
                let ok = await OsmoWaker.wake(self.camera, by: way, board: self.engine)
                if !ok, !Task.isCancelled { self.message = Self.stillAsleep }
                self.cameraRest = nil
            }
            return
        }
        wantAwake = false
        boardLeft = false
        if message == Self.stillAsleep || message == Self.needsBoard { message = nil }
        guard cameraSleeps, reachable, camera.state == .ready, !camera.recording, !cameraByUs, !filming, !onCourse, !clips.busy,
              let run = runs.last, run.id != restedAfter, run.clip != nil,
              // On a hot phone the full file waits, also for the camera to be awake again.
              !fullQuality || fullVideo(run) != nil || waitingFull.contains(run.id) && !heat.getsFullVideos,
              let f = newest, let s = standing, f.time - s > 20, now - f.time < 3 else { return }
        restedAfter = run.id
        cameraRest = Task { [weak self] in
            guard let self else { return }
            if await OsmoWaker.sleep(self.camera, by: way, board: self.engine) { self.sleptSince = Date() }
            self.cameraRest = nil
        }
    }
    private static let needsBoard = "The Osmo is asleep. Turn the ignition on to wake it, or tap its screen."
    private static let stillAsleep = "The Osmo is asleep and doesn't wake up. Tap its screen."

    // MARK: Data in

    private func received(_ p: CarPacket, at arrival: Double) {
        guard active else { return }
        carCount += 1
        carSeen[p.pid] = arrival
        guard let t = sync.gpsTime(arrival: arrival) else { return }
        for (c, v) in p.values {
            car[c, default: .init()].t.append(t)
            car[c]!.v.append(v)
            if car[c]!.t.count > 20_000 { car[c]!.t.removeFirst(5_000); car[c]!.v.removeFirst(5_000) }
        }
        rawBuffer += String(format: "C,%.3f,%08X", t, p.pid)
        for (c, v) in p.values.sorted(by: { $0.key.rawValue < $1.key.rawValue }) { rawBuffer += ",\(c.rawValue)=\(v)" }
        rawBuffer += ",raw:" + p.data.map { String(format: "%02X", $0) }.joined() + "\n"
    }

    private func received(_ f: GPSFix, at arrival: Double) {
        guard active else { return }
        sync.fix(gpsTime: f.time, arrival: arrival)
        rawBuffer += String(format: "G,%.3f,%.7f,%.7f,%.3f,%.2f,%.2f,%d,%d\n", f.time, f.lat, f.lon, f.speed, f.heading, f.hAcc, f.sats, f.good ? 1 : 0)

        if f.good { newest = f }
        if f.good, f.speed > 3 { inCar = true }
        if camera.asleep, f.good, f.speed > 1.5 { wantAwake = true }
        // Leaving grid ends a download, so that the remote is back long before the start.
        if f.good, f.speed > 2 {
            if let s = standing, f.time - s > 15 { clips.cancel() }
            standing = nil
        } else if f.good, f.speed < 0.5, standing == nil { standing = f.time }
        let launching = f.good && detector.state == .waiting && bothPedals(f)
        // Not for someone standing at the start with the Dragy in a pocket.
        if launching || f.good && (inCar || carConnected) && detector.staged(f) {
            // The next run comes first.
            clips.cancel()
            startCamera()
        }
        // The camera may have been busy with the last clip at the start.
        if onCourse { startCamera() }

        switch scout?.push(f) {
        case .launched: startCamera()
        case .finished(let pass): if refit(to: pass) { return }
        case .abandoned: if !onCourse { dropCamera() }
        case nil: break
        }
        let event = detector.push(f)
        // Before the run is saved: then the page has its exact time.
        live.push(f, detector, event)
        switch event {
        case .launched:
            onCourse = true
            startCamera()
            startCues()
        case .finished(let pass):
            onCourse = false
            stopCamera()
            endCues()
            finished(pass)
        case .abandoned:
            onCourse = false
            endCues()
            dropCamera()
        case nil:
            // Staged, but then drove off somewhere else.
            if cameraByUs, detector.state == .waiting,
               course.map({ $0.start.distance(f) > 100 }) ?? (now - (cameraStart ?? now) > 180) {
                dropCamera()
            }
        }
        if let due = tracker?.push(f) { give(due) }
    }

    // MARK: Cues

    func setCues(_ on: Bool) {
        objectWillChange.send()
        cuesOn = on
        if on { sound.prepare() } else { endCues() }
    }
    func mute(_ id: String, _ on: Bool) { if on { cuesMuted.insert(id) } else { cuesMuted.remove(id) } }
    func preview(_ a: CueAction) {
        guard !onCourse else { return }
        show(a, for: 1.2)
    }

    private func startCues() {
        cuesGiven = []
        guard cuesOn, let p = cuePlan else { return }
        let cues = p.cues.filter { !cuesMuted.contains($0.id) }
        // The Dragy's position is about 0.1 s old when it gets here.
        tracker = cues.isEmpty ? nil : CueTracker(plan: p, cues: cues, lead: 1.5 + 0.1 + sound.delay)
    }
    private func give(_ due: CueTracker.Due) {
        cuesGiven.append(due.cue)
        show(due.cue.action, for: due.seconds)
    }
    private func show(_ a: CueAction, for seconds: Double) {
        sound.play(a)
        cueShown = a
        cueOff?.cancel()
        cueOff = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !Task.isCancelled else { return }
            self?.cueShown = nil
        }
    }
    private func endCues() {
        tracker = nil
        cueOff?.cancel()
        cueShown = nil
    }

    /// The first run ended without a time from the walked lines. True if new lines gave it one.
    private func refit(to pass: Pass) -> Bool {
        scout = RunDetector()
        guard runs.isEmpty, let c = course else { return false }
        switch CourseWalk.refit(c, to: pass) {
        case .good(let new):
            course = new
            saveCourse()
            detector = RunDetector(course: new)
            onCourse = false
            stopCamera()
            finished(pass)
            message = "The lines from your walk didn't fit this run, so the run set them. Check them under Course."
            return true
        case .unfinished:
            message = "This run didn't reach the finish you walked, so it has no time."
        case nil: break
        }
        if !onCourse { dropCamera() }
        return false
    }

    /// Stops filming something that wasn't a run.
    private func dropCamera() {
        stopCamera()
        cameraStart = nil
        cameraStop = nil
    }

    /// Standing with brake and gas held together, by the newest car data.
    private func bothPedals(_ f: GPSFix) -> Bool {
        func latest(_ c: CarChannel) -> Double {
            guard let s = car[c], let t = s.t.last, let v = s.v.last, abs(f.time - t) < 0.5 else { return 0 }
            return v
        }
        return f.speed < RunDetector.stopSpeed && latest(.brake) >= SavedRun.heldBrake && latest(.throttle) >= SavedRun.heldGas
    }

    private func startCamera() {
        if autoCamera, !filming { filming = true }
        guard autoCamera, !cameraByUs, camera.state == .ready, !camera.recording else { return }
        cameraByUs = true
        cameraStart = now
        cameraStop = nil
        camera.record(true)
    }

    private func stopCamera() {
        if filming { filming = false }
        guard cameraByUs else { return }
        cameraByUs = false
        cameraStop = now
        camera.record(false)
    }

    /// The phone's clock, brought to GPS time.
    private var now: Double {
        let t = Date().timeIntervalSince1970
        return sync.gpsTime(arrival: t) ?? t
    }

    // MARK: Videos

    /// Fetches the videos of this course's runs that aren't on the phone yet.
    func getClips(only: String? = nil, joinWithin: Double = 300) {
        let last = runs.last?.id
        let wants = runs.compactMap { r -> ClipFetcher.Want? in
            guard r.clip == nil, only == nil || only == r.id, let a = r.cameraStart, let b = r.cameraStop else { return nil }
            return .init(run: r.id, started: a, seconds: b - a, newest: r.id == last, thenFull: fullQuality && heat.getsFullVideos)
        }
        fetch(wants, joinWithin: joinWithin)
    }
    /// The camera's own file of a run that already has its small copy, for a video to share.
    func getFullVideo(_ id: String) {
        guard let r = runs.first(where: { $0.id == id }), let clip = r.clip, let a = r.cameraStart else { return }
        fetch([.init(run: id, started: a, seconds: 0, newest: false, full: clip)], joinWithin: 300)
    }
    var canGetClips: Bool { !example && !onCourse && !cameraByUs && !cameraLent && !clips.busy && !camera.recording && !camera.asleep }

    private func fetch(_ wants: [ClipFetcher.Want], joinWithin: Double) {
        guard !wants.isEmpty, !example, !onCourse, !cameraByUs, !cameraLent, !clips.busy, !camera.asleep, cameraRest == nil else { return }
        camera.stop()
        UIApplication.shared.isIdleTimerDisabled = true
        clips.start(wants, taken: Set(runs.compactMap(\.clip)), joinWithin: joinWithin) { [weak self] id, clip, file, full in
            self?.keep(file, clip: clip, run: id, full: full)
        } done: { [weak self] in
            guard let self else { return }
            UIApplication.shared.isIdleTimerDisabled = self.active
            if self.active, self.autoCamera { self.camera.start() }
        }
    }

    private func keep(_ file: URL, clip: String, run id: String, full: Bool) {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { return }
        let to = full ? Self.fullFile(runs[i]) : Self.clipFile(runs[i])
        do {
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: file, to: to)
            guard !full else { objectWillChange.send(); return }
            runs[i].clip = clip
            save(runs[i])
            if active, fullQuality, !heat.getsFullVideos { waitingFull.append(id) }
            if askAfterRun, active, id == runs.last?.id, ClaudeKey.value != nil { askClaude(id) }
        } catch { message = "Couldn't save the video: \(error.localizedDescription)" }
    }

    private var coachClips: [String: VideoCoach.Clip] {
        Dictionary(uniqueKeysWithValues: runs.compactMap { r in video(r).map { (r.id, VideoCoach.Clip(url: $0.url, start: $0.start)) } })
    }
    private func courseCones(_ r: SavedRun, _ report: CoachReport) -> [VideoCoachRequest.Cone] {
        VideoCoachRequest.cones(course?.walk, run: r, runs: runs, sections: report.sections ?? [])
    }
    /// The run as one file for the Claude app. Without a key, on the person's own Claude plan.
    func claudeFile(_ id: String) async -> URL? {
        guard !example, let i = runs.firstIndex(where: { $0.id == id }), let report = await CoachEngine.report(runs: runs, focus: id), report.error == nil,
              i < runs.count, runs[i].id == id else { return nil }
        return try? await VideoCoach.file(report, run: id, cones: runs[i].cones, course: courseCones(runs[i], report), clips: coachClips, name: "Run \(i + 1)")
    }
    /// Only when asked, or after a new run with a key saved.
    func askClaude(_ id: String) {
        guard asking == nil, !example, let run = runs.first(where: { $0.id == id }), let key = ClaudeKey.value else { return }
        let all = runs, clips = coachClips, walk = course?.walk
        asking = id
        askProblem = nil
        Task { [weak self] in
            var problem: String?, advice: VideoAdvice?
            do {
                guard let report = await CoachEngine.report(runs: all, focus: id), report.error == nil else {
                    throw VideoCoachRequest.Failure(text: "This run has too few GPS samples to pick pictures.")
                }
                advice = try await VideoCoach.ask(report, run: id, cones: run.cones, course: VideoCoachRequest.cones(walk, run: run, runs: all, sections: report.sections ?? []), clips: clips, key: key)
            } catch let e as VideoCoachRequest.Failure { problem = e.text } catch { problem = error.localizedDescription }
            guard let self else { return }
            self.asking = nil
            if let problem { self.askProblem = (id, problem) }
            guard let advice, let i = self.runs.firstIndex(where: { $0.id == id }) else { return }
            self.runs[i].advice = advice
            self.save(self.runs[i])
        }
    }

    private static func clipFile(_ r: SavedRun) -> URL { folder(r.day).appendingPathComponent("\(r.id).mp4") }
    func video(_ r: SavedRun) -> (url: URL, start: Double)? {
        guard r.clip != nil, let c = r.cameraStart else { return nil }
        return (Self.clipFile(r), r.start - c - UserDefaults.standard.double(forKey: OverlayPrefs.shift))
    }
    private static func fullFile(_ r: SavedRun) -> URL { folder(r.day).appendingPathComponent("\(r.id)_full.mp4") }
    func fullVideo(_ r: SavedRun) -> (url: URL, start: Double)? {
        guard let v = video(r), FileManager.default.fileExists(atPath: Self.fullFile(r).path) else { return nil }
        return (Self.fullFile(r), v.start)
    }

    private func finished(_ pass: Pass) {
        // Also when the run gets no time, or the next one would take over this clip.
        defer { cameraStart = nil; cameraStop = nil }
        if course == nil {
            course = CourseBuilder.guess(from: pass, id: "course_\(Int(pass.start))")
            detector.course = course
            saveCourse()
        }
        guard let c = course, let cut = CourseBuilder.cut(pass, c) else {
            message = "A run ended, but it didn't cross both lines, so it has no time."
            return
        }
        let from = pass.start - 1, to = (pass.fixes.last?.time ?? cut.finish) + 1
        var slice: [String: SavedRun.Car] = [:]
        for (ch, s) in car {
            guard let a = s.t.firstIndex(where: { $0 >= from }) else { continue }
            let b = s.t.lastIndex { $0 <= to } ?? a
            if b > a { slice[ch.rawValue] = .init(t: Array(s.t[a...b]), v: Array(s.v[a...b])) }
        }
        let run = SavedRun(id: "r\(Int(cut.start * 1000))", day: Self.day(), courseId: c.id, fixes: pass.fixes, car: slice,
                           start: cut.start, finish: cut.finish, gpsName: gps.name, cameraStart: cameraStart, cameraStop: cameraStop,
                           cues: cuesGiven.isEmpty ? nil : cuesGiven)
        cuesGiven = []
        runs.append(run)
        live.result(run)
        LinkLog.shared.add("run", String(format: "saved %@, %.3f s", run.id, run.time))
        touched()
        readUntil = Date().addingTimeInterval(PhoneHeat.readAfterRun)
        scout = nil
        save(run)
        saveSides()
        message = nil
        selected = run.id
        refreshReport()
        // By itself once it has worked by hand: before that, the phone doesn't know the camera's Wi-Fi.
        guard autoCamera, clips.trusted, run.cameraStart != nil else { return }
        Task { [weak self] in
            // Only once the camera confirms the stop, and a second later its file is closed.
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.active, !self.filming else { return }
                if !self.camera.recording { break }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.active, !self.filming, !self.camera.recording else { return }
            // One clip at a time. Older ones that are missing wait for the button, and so does this one on a phone about to shut down.
            guard self.heat.getsVideos else { return }
            self.getClips(only: run.id, joinWithin: 45)
        }
    }

    // MARK: Runs and course

    func setCones(_ id: String, _ n: Int) { change(id) { $0.cones = max(0, n) } }
    func toggleSkip(_ id: String) { change(id) { $0.skip.toggle() } }

    private func change(_ id: String, _ edit: (inout SavedRun) -> Void) {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { return }
        edit(&runs[i])
        save(runs[i])
        saveSides()
        refreshReport()
    }

    func delete(_ id: String) {
        guard let r = runs.first(where: { $0.id == id }) else { return }
        if !example {
            try? FileManager.default.removeItem(at: Self.url(r))
            RunFiles.remove(r.id, from: Self.folder(r.day))
            // The phone's copies, also the full one, which nothing would show any more. The Osmo keeps its own.
            if r.clip != nil { for u in [Self.clipFile(r), Self.fullFile(r)] { try? FileManager.default.removeItem(at: u) } }
        }
        runs.removeAll { $0.id == id }
        if selected == id { selected = runs.last?.id }
        refreshReport()
    }

    /// The course from the walk: its lines time the first run already.
    private func use(_ c: Course, _ all: WalkRecord) {
        guard runs.isEmpty else { return }
        archiveCourse()
        try? JSONEncoder().encode(all).write(to: Self.folder(Self.day()).appendingPathComponent("walk_\(c.id).json"), options: .atomic)
        course = c
        detector.course = c
        message = nil
        saveCourse()
    }
    func setSide(_ m: CourseMark, _ s: ConeSide) {
        guard let i = course?.walk?.marks.firstIndex(where: { $0.id == m.id }) else { return }
        course?.walk?.marks[i].recorded = s
        saveCourse()
    }
    func setNote(_ m: CourseMark, _ text: String) {
        guard let i = course?.walk?.marks.firstIndex(where: { $0.id == m.id }) else { return }
        course?.walk?.marks[i].note = text
        saveCourse()
    }

    /// The next run sets new lines. Runs already saved stay on the phone.
    func newCourse() {
        if example { endExample(); return }
        course = nil
        detector.course = nil
        runs = []
        if active { live.show(nil, runs: []) }
        selected = nil
        report = nil
        ideal = nil
        follow = nil
        idealFor = nil
        setPlan(nil)
        archiveCourse()
    }
    /// The cones and lines stay on the phone with the runs, under the course's name.
    private func archiveCourse() {
        let now = Self.courseURL(Self.day())
        guard let old = (try? Data(contentsOf: now)).flatMap({ try? JSONDecoder().decode(Course.self, from: $0) }) else { return }
        let to = Self.folder(Self.day()).appendingPathComponent("\(old.id).json")
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.moveItem(at: now, to: to)
    }
    /// Which side each cone is on, for working on the line after the event.
    private func saveSides() {
        guard let w = course?.walk, !w.marks.isEmpty, let any = runs.last else { return }
        let sides = SavedRun.conePasses(w, run: any, runs: runs).map(\.side)
        guard sides != w.marks.map(\.side) else { return }
        for (i, s) in sides.enumerated() { course?.walk?.marks[i].side = s }
        saveCourse()
    }

    /// Moves the start or finish line along the course and times every run again.
    func moveLine(start: Bool, by metres: Double) {
        guard var c = course, let path = runs.first.map({ Pass(fixes: $0.fixes) }) ?? c.walk?.pass else { return }
        if start { c.start = CourseBuilder.moved(c.start, along: path, metres: metres) }
        else { c.finish = CourseBuilder.moved(c.finish, along: path, metres: metres) }
        let cuts = runs.map { CourseBuilder.cut(Pass(fixes: $0.fixes), c) }
        guard cuts.allSatisfy({ $0 != nil }) else {
            message = "The line can't go there: not every run crosses it."
            return
        }
        message = nil
        course = c
        detector.course = c
        saveCourse()
        for i in runs.indices { runs[i].start = cuts[i]!.start; runs[i].finish = cuts[i]!.finish; save(runs[i]) }
        refreshReport()
    }

    private var lastStaging: GPSFix? { runs.lazy.reversed().compactMap { $0.staging?.spot }.first }

    private func setPlan(_ p: CuePlan?) {
        // A cue turned off for this corner stays off only as long as it is the same cue.
        cuesMuted.formIntersection(p?.cues.map(\.id) ?? [])
        cuePlan = p
    }

    func refreshReport() {
        // Also after a line moved or a run was deleted.
        detector.staging = lastStaging
        if active { live.show(course, runs: runs) }
        reportTask?.cancel()
        follow = nil
        guard let id = selected ?? runs.last?.id else { report = nil; ideal = nil; idealFor = nil; setPlan(nil); return }
        let latest = runs.last { !$0.skip }?.id
        let all = runs
        thinking = true
        reportTask = Task { [weak self] in
            let r = await CoachEngine.report(runs: all, focus: id)
            var plan = r?.cuePlan
            if let latest, latest != id { plan = await CoachEngine.report(runs: all, focus: latest)?.cuePlan }
            guard let self, !Task.isCancelled else { return }
            self.setPlan(plan)
            self.report = r
            self.thinking = false
            // Takes a second or two, so after the advice. Only again when a time, a run or the walk changed.
            let walk = self.course?.walk, known = !(walk?.marks ?? []).isEmpty || !(walk?.walls ?? []).isEmpty
            let key = all.map { "\($0.id) \($0.start) \($0.finish) \($0.skip)" } + ["\(self.course?.id ?? "") \(known)"]
            let old = self.idealFor == key ? self.ideal : nil, same = self.idealFor == key
            let (line, follow) = await Task.detached(priority: .utility) { () -> (IdealLine?, IdealLine.Follow?) in
                // One run without cones leaves no room for another line.
                let line = same ? old : all.filter { !$0.skip }.count > 1 || known ? IdealLine(runs: all, walk: walk) : nil
                return (line, all.first { $0.id == id }.flatMap { line?.follow($0) })
            }.value
            guard !Task.isCancelled else { return }
            self.idealFor = key
            self.ideal = line
            self.follow = follow
        }
    }

    // MARK: Files (Documents/Track/<day>, visible in the Files app)

    static func day(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
    private static func folder(_ day: String) -> URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Track/\(day)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private static func url(_ r: SavedRun) -> URL { folder(r.day).appendingPathComponent("\(r.id).json") }
    private static func courseURL(_ day: String) -> URL { folder(day).appendingPathComponent("course.json") }

    private func save(_ r: SavedRun) {
        guard !example else { return }
        do { try JSONEncoder().encode(r).write(to: Self.url(r), options: .atomic) }
        catch { message = "Couldn't save the run: \(error.localizedDescription)" }
        RunFiles.write(r, to: Self.folder(r.day)) { [weak self] in self?.message = $0 }
    }
    private func saveCourse() {
        guard !example, let c = course, let d = try? JSONEncoder().encode(c) else { return }
        try? d.write(to: Self.courseURL(Self.day()), options: .atomic)
    }

    /// Today's course and its runs, so closing the app between runs loses nothing.
    private func load() {
        let day = Self.day()
        course = (try? Data(contentsOf: Self.courseURL(day))).flatMap { try? JSONDecoder().decode(Course.self, from: $0) }
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder(day), includingPropertiesForKeys: nil)) ?? []
        runs = files.filter { $0.lastPathComponent.hasPrefix("r") && $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(SavedRun.self, from: $0) } }
            .filter { $0.courseId == course?.id }
            .sorted { $0.start < $1.start }
        selected = runs.last?.id
        refreshReport()
    }

    /// RaceChrono's CSV layout, for sharing a run.
    func csv(_ r: SavedRun) -> URL? {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("run_\(r.day)_\(r.id).csv")
        return (try? r.raceChronoCSV().write(to: u, atomically: true, encoding: .utf8)) == nil ? nil : u
    }

    /// Everything received, as it came. If a run is ever missed, it can be cut from this.
    private func openRaw() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH-mm-ss"
        let u = Self.folder(Self.day()).appendingPathComponent("log_\(f.string(from: Date())).txt")
        FileManager.default.createFile(atPath: u.path, contents: nil)
        raw = try? FileHandle(forWritingTo: u)
        rawBuffer = ""
    }
    private func flushRaw() {
        guard !rawBuffer.isEmpty else { return }
        try? raw?.write(contentsOf: Data(rawBuffer.utf8))
        rawBuffer = ""
    }

    // MARK: Example

    /// Three made-up runs through the same code as real ones, to look around at home.
    func showExample() {
        guard !active else { return }
        example = true
        course = nil
        runs = []
        var d = RunDetector()
        for (i, slow) in SampleDrive.exampleSlow.enumerated() {
            for f in SampleDrive.fixes(from: 1_800_000_000 + Double(i) * 600, slow: slow) {
                guard case .finished(let p)? = d.push(f) else { continue }
                if course == nil { course = CourseBuilder.guess(from: p, id: "example"); d.course = course }
                guard let c = course, let cut = CourseBuilder.cut(p, c) else { continue }
                runs.append(SavedRun(id: "r\(Int(cut.start * 1000))", day: "example", courseId: c.id, fixes: p.fixes, car: [:],
                                     start: cut.start, finish: cut.finish, gpsName: "Example"))
            }
        }
        selected = runs.last?.id
        refreshReport()
    }

    func endExample() {
        example = false
        load()
    }
}
