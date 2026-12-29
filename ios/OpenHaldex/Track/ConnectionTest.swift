import AVKit
import SwiftUI

/// Tries the Dragy and the Osmo one at a time, standing still.
@MainActor
final class ConnectionTest: ObservableObject {
    enum Step: Equatable { case waiting, running(String), ok(String), failed(String) }

    @Published private(set) var testingGPS = false
    @Published private(set) var testingCamera = false
    @Published private(set) var connect = Step.waiting
    @Published private(set) var record = Step.waiting
    @Published private(set) var download = Step.waiting
    @Published private(set) var online = Step.waiting
    @Published private(set) var asleep = Step.waiting
    @Published private(set) var awake = Step.waiting
    @Published private(set) var clip: URL?

    private let session: TrackSession
    private let gps: GpsLink, camera: OsmoLink, clips: ClipFetcher
    private var task: Task<Void, Never>?
    /// The newest Osmo test, also of a page that was left, which may still be letting go of the camera.
    private static var latest: Task<Void, Never>?
    /// Told to record, and not yet known to have stopped.
    private var mayRecord = false

    init(session: TrackSession) {
        self.session = session
        gps = session.gps
        camera = session.camera
        clips = session.clips
        // Left over when the app was closed during a test.
        Self.deleteClip()
    }

    func toggleGPS() {
        guard testingGPS || !session.active else { return }
        testingGPS.toggle()
        LinkLog.shared.add("test", testingGPS ? "Dragy test on" : "Dragy test off")
        if testingGPS { gps.start() } else if !session.active { gps.stop() }
    }

    /// `onlySleep` leaves out the clip.
    func startCamera(onlySleep: Bool = false) {
        guard !testingCamera, !clips.busy, !session.active else { return }
        testingCamera = true
        connect = .running("Searching. Is the Osmo on?")
        record = .waiting
        download = .waiting
        online = .waiting
        asleep = .waiting
        awake = .waiting
        left = false
        clip = nil
        Self.deleteClip()
        LinkLog.shared.add("test", "Osmo test started")
        UIApplication.shared.isIdleTimerDisabled = true
        let before = Self.latest
        task = Task { [weak self] in
            await before?.value
            await self?.cameraSteps(onlySleep)
        }
        Self.latest = task
    }

    /// When the page is left. The test clip goes too, now or when a running test has ended.
    func stop() {
        if testingGPS { toggleGPS() }
        stopCamera()
        left = true
        clip = nil
        Self.deleteClip()
    }
    private var left = false

    /// The small copy. The full file is deleted as soon as it has arrived. Clips of runs are kept
    /// elsewhere, in the Track folder.
    nonisolated private static let clipFile = FileManager.default.temporaryDirectory.appendingPathComponent("osmo-test.mp4")
    static func deleteClip() { try? FileManager.default.removeItem(at: clipFile) }

    func stopCamera() {
        guard testingCamera else { return }
        if clips.busy { clips.cancel() }
        task?.cancel()
    }

    private func cameraSteps(_ onlySleep: Bool) async {
        session.cameraLent = true
        await runSteps(onlySleep)
        if mayRecord { await endRecording() }
        session.cameraLent = false
        // A session started meanwhile keeps the remote.
        if !(session.active && session.autoCamera) { camera.stop() }
        func ended(_ s: Step) -> Step { if case .running = s { return .failed("Stopped.") } else { return s } }
        connect = ended(connect)
        record = ended(record)
        download = ended(download)
        online = ended(online)
        asleep = ended(asleep)
        awake = ended(awake)
        LinkLog.shared.add("test", "connect \(connect), record \(record), download \(download), sleep \(asleep), wake \(awake)")
        LinkLog.shared.add("test", "Osmo test ended")
        UIApplication.shared.isIdleTimerDisabled = session.active
        testingCamera = false
        if left { clip = nil; Self.deleteClip() }
    }

    /// Also when the test was stopped before the camera said it is recording, or the
    /// connection was lost since: then it waits a while for the remote to come back.
    private func endRecording() async {
        func pause() async { try? await Task.detached { try await Task.sleep(nanoseconds: 100_000_000) }.value }
        let back = Date().addingTimeInterval(10)
        while camera.state != .ready, camera.state != .off, camera.state != .rejected, Date() < back { await pause() }
        guard camera.state == .ready else { return }
        camera.record(false)
        // At least 1.5 s, as an unconfirmed start doesn't show in `recording`. The remote repeats the command until 4.5 s.
        let sent = Date()
        while -sent.timeIntervalSinceNow < (camera.recording ? 5 : 1.5) { await pause() }
        mayRecord = false
    }

    /// Looks every 0.1 s until true. False when time is up or the test was stopped.
    private func wait(_ seconds: Double, for done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Task.isCancelled || Date() > end { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !Task.isCancelled
    }

    private func runSteps(_ onlySleep: Bool) async {
        camera.start()
        let connected = await wait(60) {
            if camera.state == .approve, connect != .running("Accept the phone on the camera's screen.") {
                connect = .running("Accept the phone on the camera's screen.")
            }
            return camera.state == .ready || camera.state == .rejected
        }
        guard connected, camera.state == .ready else {
            if !Task.isCancelled {
                connect = .failed(camera.state == .off ? "Bluetooth is off or not allowed for OpenHaldex."
                                  : camera.problem ?? "No answer from the camera within a minute.")
            }
            return
        }
        connect = .ok(camera.name)
        guard !onlySleep else { await sleepAndWake(); return }

        record = .running("Starting")
        mayRecord = true
        camera.record(true)
        let started = Date().timeIntervalSince1970
        guard await wait(7, for: { camera.recording || camera.problem != nil }), camera.recording else {
            if !Task.isCancelled { record = .failed(camera.problem ?? "The camera didn't start recording.") }
            return
        }
        record = .running("Recording 6 seconds. Does the camera show it?")
        _ = await wait(6) { false }
        guard !Task.isCancelled else { return }
        camera.record(false)
        let seconds = Date().timeIntervalSince1970 - started
        guard await wait(7, for: { !camera.recording || camera.problem != nil }), !camera.recording, camera.state == .ready else {
            if !Task.isCancelled { record = .failed(camera.problem ?? "The camera didn't stop recording.") }
            return
        }
        mayRecord = false
        record = .ok("Started and stopped")

        download = .running("Closing the clip")
        _ = await wait(3) { false }
        guard !Task.isCancelled else { return }
        camera.stop()
        download = .running("See below")
        var finished = false
        clips.start([.init(run: "test", started: started, seconds: seconds, newest: true, thenFull: true)], taken: [], joinWithin: 300) { [weak self] _, name, file, full in
            guard !full else { try? FileManager.default.removeItem(at: file); return }
            let to = Self.clipFile
            Self.deleteClip()
            guard (try? FileManager.default.moveItem(at: file, to: to)) != nil else { return }
            LinkLog.shared.add("test", "saved \(name)")
            self?.clip = to
        } done: { finished = true }
        // Runs until the download itself ends, also after a cancel, so the camera is handed back.
        while !finished { try? await Task.detached { try await Task.sleep(nanoseconds: 200_000_000) }.value }
        if clip != nil {
            if case .failed(let why) = clips.phase { download = .failed("Small copy on the phone, but the full quality failed: \(why)") }
            else { download = .ok("Small copy on the phone" + (clips.fullSpeed.map { ". Full quality: \($0)" } ?? "")) }
        } else if case .failed(let why) = clips.phase { download = .failed(why) }
        guard clip != nil, !Task.isCancelled else { return }
        if ClipFetcher.onCameraWiFi() {
            online = .running("Checking")
            let net = await ClipFetcher.online()
            guard !Task.isCancelled else { return }
            online = net.phone ? .ok("Every app is online over mobile data")
                : net.app ? .failed("Only this app can use mobile data. Other apps have no internet.") : .failed("No internet while the phone is on this Wi-Fi.")
        } else { online = .ok("The phone wasn't on the Osmo's Wi-Fi any more") }
        await sleepAndWake()
    }

    /// Sleep should end the camera's Wi-Fi, so that the phone gets its internet back.
    private func sleepAndWake() async {
        asleep = .running("Connecting the remote again")
        camera.start()
        guard await wait(20, for: { camera.state == .ready }) else {
            if !Task.isCancelled { asleep = .failed("The remote didn't connect again.") }
            return
        }
        asleep = .running("Sending the camera to sleep")
        let wifi = ClipFetcher.onCameraWiFi(), sent = Date()
        guard await camera.sleep() else {
            if !Task.isCancelled { asleep = .failed("The camera didn't agree to sleep.") }
            return
        }
        if wifi {
            asleep = .running("Asleep. Waiting for its Wi-Fi to go off")
            let off = await wait(40, for: { !ClipFetcher.onCameraWiFi() })
            guard !Task.isCancelled else { return }
            let s = Int(-sent.timeIntervalSinceNow)
            LinkLog.shared.add("test", off ? "phone off the camera's Wi-Fi \(s) s after sleep" : "phone still on the camera's Wi-Fi after sleep")
            asleep = off ? .ok("Asleep, and its Wi-Fi was off after \(s) s") : .failed("Asleep, but the phone is still on its Wi-Fi after 40 s.")
        } else { asleep = .ok("Asleep. The phone wasn't on its Wi-Fi any more") }
        // Both ways first. If that works, each alone, and nothing at all, to see what did it.
        let rounds: [(name: String, ways: [OsmoLink.Waking])] = [("both commands", [.power, .button]), ("the power command", [.power]),
                                                                 ("a button press", [.button]), ("no command", [])]
        var woke: [String] = []
        for (i, r) in rounds.enumerated() {
            if i > 0 {
                awake = .running("\(woke.joined(separator: ". ")). Asleep again for try \(i + 1) of \(rounds.count)")
                LinkLog.shared.add("test", "try \(i + 1): \(r.name)")
                guard await camera.sleep() else { break }
            } else { awake = .running("Waking it in 15 seconds. Don't touch it. This can take 5 minutes") }
            _ = await wait(15) { false }
            guard !Task.isCancelled else { return }
            awake = .running((woke + ["Try \(i + 1) of \(rounds.count): \(r.name). Don't touch the camera"]).joined(separator: ". "))
            guard let s = await camera.wake(r.ways) else {
                if Task.isCancelled { return }
                awake = woke.isEmpty ? .failed("It didn't wake within 4 minutes. Switch it on by its button.")
                    : .ok("\(woke.joined(separator: ". ")). Not with \(r.name)")
                return
            }
            woke.append("Woke \(s) s after \(r.name)")
            // Awake for a moment, so that the next sleep is a real one.
            _ = await wait(5) { false }
            guard !Task.isCancelled else { return }
        }
        awake = .ok(woke.joined(separator: ". "))
    }
}

struct ConnectionTestView: View {
    @StateObject private var test: ConnectionTest
    @ObservedObject private var session: TrackSession
    @ObservedObject private var gps: GpsLink
    @ObservedObject private var clips: ClipFetcher
    @State private var log: URL?
    @State private var player: AVPlayer?

    init(session: TrackSession) {
        _test = StateObject(wrappedValue: ConnectionTest(session: session))
        self.session = session
        gps = session.gps
        clips = session.clips
    }

    var body: some View {
        ThemedList {
            Section {
                Button(test.testingGPS ? "Stop" : "Test the Dragy") { test.toggleGPS() }.font(.headline).disabled(session.active)
                if test.testingGPS {
                    row("Connected", gps.state == .ready ? .ok(gps.name + (gps.battery.map { ", \($0)% battery" } ?? ""))
                        : gps.state == .off ? .failed("Bluetooth is off or not allowed for OpenHaldex.") : .running("Searching. Is the Dragy on?"))
                    row("Sends data", gps.rate > 0 ? .ok("\(gps.rate) times a second") : after(.ready, "Waiting"))
                    row("Knows where it is", position)
                    row("Full speed, 25 Hz", gps.rate >= 22 ? .ok("\(gps.rate) Hz") : gps.problem.map { .failed($0) } ?? after(.ready, "Waiting"))
                }
            } header: {
                SectionTitle("Dragy").textCase(nil)
            } footer: { Text("Do this outside. A cold start can take a minute or two.") }

            Section {
                Button(test.testingCamera ? "Stop" : "Test the Osmo") { test.testingCamera ? test.stopCamera() : test.startCamera() }.font(.headline).disabled(session.active)
                if !test.testingCamera { Button("Test only sleep and wake") { test.startCamera(onlySleep: true) }.disabled(session.active) }
                if test.testingCamera || test.connect != .waiting {
                    row("Connected", test.connect)
                    row("Records", test.record)
                    row("Sends the clip", test.download)
                    if test.online != .waiting { row("Internet on the Osmo's Wi-Fi", test.online) }
                    if test.asleep != .waiting {
                        row("Sleeps", test.asleep)
                        row("Wakes up", test.awake)
                    }
                    ClipProgress(clips: clips)
                    if let player { VideoPlayer(player: player).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10)) }
                    if let clip = test.clip { ShareLink("Share or save the clip", item: clip) }
                }
            } header: {
                SectionTitle("Osmo").textCase(nil)
            } footer: { Text("Switch the camera on. It records one short clip, which stays on the card, then sleeps and wakes up. The copy on the phone is deleted when you leave this page.") }

            Section {
                if let log { ShareLink("Share the test log", item: log) }
            } footer: { Text("If something fails, send this log. It has no positions and no Wi-Fi password.") }
        }
        .navigationTitle("Test connections")
        .onChange(of: test.clip) { _, url in
            player = url.map { AVPlayer(url: $0) }
            player?.isMuted = true
            player?.play()
        }
        .task {
            while !Task.isCancelled {
                let u = FileManager.default.temporaryDirectory.appendingPathComponent("connection-test.txt")
                if (try? LinkLog.shared.text.write(to: u, atomically: true, encoding: .utf8)) != nil { log = u }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .onDisappear { player?.pause(); test.stop() }
    }

    private func after(_ s: GpsLink.LinkState, _ text: String) -> ConnectionTest.Step { gps.state == s ? .running(text) : .waiting }

    private var position: ConnectionTest.Step {
        guard let f = gps.shown else { return after(.ready, "Waiting") }
        return f.good ? .ok(String(format: "within %.1f ft, %d satellites", f.hAcc * 3.281, f.sats)) : .running("\(f.sats) satellites so far")
    }

    private func row(_ title: String, _ step: ConnectionTest.Step) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            switch step {
            case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
            case .running: ProgressView().controlSize(.small)
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.cyan)
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.pink)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                switch step {
                case .waiting: EmptyView()
                case .running(let t), .ok(let t), .failed(let t): Text(t).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
