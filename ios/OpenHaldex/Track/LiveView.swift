import SwiftUI

/// What the live page shows, apart from the session: it changes ten times a second, and only
/// this page should be drawn again for that.
@MainActor
final class LiveFeed: ObservableObject {
    @Published private(set) var now = LiveRun()
    @Published private(set) var map: LiveMap?
    /// Playing the example instead of a session.
    @Published private(set) var demo = false
    /// The run to beat counts its cones; `pace` is its bare time, which the gap is measured against.
    private(set) var best: Double?, pace: Double?, newest: Double?, count = 0
    /// The newest run's result against the best one before it, cones included.
    private(set) var change: Double?
    private var live = LiveRun()
    private var sent = 0.0
    private var heard = Date()
    private var play: Task<Void, Never>?

    func reset(_ course: Course?, runs: [SavedRun]) {
        endDemo()
        live = LiveRun()
        heard = Date()
        show(course, runs: runs)
        now = live
    }
    /// After a run, a new course or a moved line.
    func show(_ course: Course?, runs: [SavedRun]) {
        let best = runs.filter { !$0.skip }.min { $0.scored < $1.scored }
        live.against(best)
        self.best = best?.scored
        pace = best?.time
        let before = runs.dropLast().filter { !$0.skip }.map(\.scored).min()
        change = runs.last.flatMap { r in before.map { r.scored - $0 } }
        newest = runs.last?.time
        count = runs.count
        let m = LiveMap(course, run: best ?? runs.last)
        if map != m { map = m }
    }
    func push(_ f: GPSFix, _ d: RunDetector, _ e: RunDetector.Event?) {
        heard = Date()
        let was = live.phase
        let missed = live.miss
        live.push(f, d, e)
        if !demo, !Self.same(was, live.phase) || live.miss != nil && live.miss != missed { LinkLog.shared.add("run", "\(live.phase)" + (live.miss.map { ", \($0)" } ?? "")) }
        guard e != nil || f.time - sent >= 0.095 || f.time < sent || !Self.same(was, live.phase) else { return }
        sent = f.time
        // A session gets this when the run is saved.
        if demo, live.phase == .finished { newest = live.time; count = 2; change = live.gap; best = min(best ?? live.time, live.time) }
        now = live
    }
    func result(_ r: SavedRun) { live.result(r); now = live }
    /// Once a second.
    func tick() {
        guard -heard.timeIntervalSinceNow > 2 else { return }
        live.silent()
        if now != live { now = live }
    }
    private static func same(_ a: LiveRun.Phase, _ b: LiveRun.Phase) -> Bool {
        if case .toStart = a, case .toStart = b { return true }
        return a == b
    }
    /// The page stays lit while the car moves. In grid it may go dark.
    var busy: Bool {
        if case .noGPS = now.phase { return false }
        return now.phase == .running || (now.fix?.speed ?? 0) > 0.5
    }

    /// A made-up run in real time, to see the page at home.
    func startDemo() {
        var d = RunDetector(), best: SavedRun?
        for f in SampleDrive.fixes(from: 1_800_000_000, slow: SampleDrive.exampleSlow[0]) {
            guard case .finished(let p)? = d.push(f), let c = CourseBuilder.guess(from: p, id: "example"), let cut = CourseBuilder.cut(p, c) else { continue }
            d.course = c
            best = SavedRun(id: "r", day: "example", courseId: c.id, fixes: p.fixes, car: [:], start: cut.start, finish: cut.finish)
        }
        guard let best else { return }
        let course = d.course
        reset(course, runs: [best])
        demo = true
        play = Task { [weak self] in
            var d = RunDetector(course: course)
            let fixes = SampleDrive.fixes(from: 1_800_001_000, slow: SampleDrive.exampleSlow[1]), from = Date(), first = fixes[0].time
            for f in fixes {
                let wait = f.time - first + from.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                guard let self, !Task.isCancelled else { return }
                let e = d.push(f)
                self.push(f, d, e)
            }
        }
    }
    func endDemo() {
        play?.cancel()
        play = nil
        if demo { map = nil; demo = false }
    }
}

/// The whole screen during a session. What matters changes, so the page does too:
/// on course only the gap to the best run, after the finish the time, in between whether the next run will start.
struct LiveView: View {
    @ObservedObject var session: TrackSession
    @ObservedObject private var feed: LiveFeed
    @ObservedObject private var gps: GpsLink
    @ObservedObject private var camera: OsmoLink
    @State private var askEnd = false
    @State private var largeMap = false

    init(session: TrackSession) {
        self.session = session
        feed = session.live
        gps = session.gps
        camera = session.camera
    }

    private var now: LiveRun { feed.now }

    static let ahead = Color(red: 0.20, green: 0.95, blue: 0.45), behind = Color(red: 1.00, green: 0.30, blue: 0.35)

    var body: some View {
        if feed.demo || session.active && session.liveShown {
            GeometryReader { g in
                let wide = g.size.width > g.size.height
                Group {
                    switch now.phase {
                    case .running: wide ? AnyView(runWide(g.size)) : AnyView(runTall(g.size))
                    case .finished: wide ? AnyView(doneWide(g.size)) : AnyView(doneTall(g.size))
                    default: wide ? AnyView(waitWide(g.size)) : AnyView(waitTall(g.size))
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .foregroundStyle(.white)
            .background(Color.black.ignoresSafeArea())
            .onChange(of: now.phase == .running) { _, on in if on { largeMap = false } }
            .confirmationDialog("End the session?", isPresented: $askEnd, titleVisibility: .visible) {
                Button("End session", role: .destructive) { session.stop() }
            } message: { Text("Runs already recorded are saved.") }
        }
    }

    // MARK: On course

    private func runTall(_ s: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) { runLine; Spacer(); map.frame(width: 104, height: 104) }.frame(height: 128, alignment: .top)
            Spacer(minLength: 0)
            hero(min(s.width * 0.45, s.height * 0.34))
            Spacer(minLength: 0)
            if now.gap != nil { plainClock(min(s.width * 0.2, 84)) }
            Spacer(minLength: 12)
            runNumbers
        }
    }
    private func runWide(_ s: CGSize) -> some View {
        HStack(spacing: 16) {
            VStack(spacing: 0) {
                HStack { runLine; Spacer() }
                Spacer(minLength: 0)
                hero(s.height * 0.62)
                Spacer(minLength: 0)
            }
            .frame(width: s.width * 0.7)
            VStack(spacing: 10) {
                map.frame(height: s.height * 0.3)
                Spacer(minLength: 0)
                if now.gap != nil { plainClock(50) }
                small("Predicted", predicted)
                small("Best run", seconds(feed.best))
            }
        }
    }

    /// The gap, or the clock while there is no run to compare with.
    private func hero(_ size: CGFloat) -> some View {
        VStack(spacing: 6) {
            if let g = now.gap {
                big(abs(g) < 0.05 ? "0.0" : String(format: "%+.1f", g), size).foregroundStyle(tint(g))
                GapBar(gap: g).frame(height: 18)
            } else {
                big(clock(now.time, 1), size)
                Text(feed.best == nil ? "First run, nothing to compare with yet" : "Off the line of your best run").font(.callout.bold()).foregroundStyle(.white.opacity(0.6))
            }
        }
    }
    /// Within what the GPS can tell it is neither.
    private func tint(_ g: Double) -> Color { abs(g) < 0.05 ? .white : g < 0 ? Self.ahead : Self.behind }
    private func big(_ t: String, _ size: CGFloat) -> some View {
        Text(t).font(.system(size: size, weight: .heavy, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.3)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity).frame(height: size)  // the height stays when the digits shrink
    }
    private func plainClock(_ size: CGFloat) -> some View { big(clock(now.time, 1), size) }

    private var runLine: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(Self.ahead).frame(width: 12, height: 12)
                Text("RUN \(feed.count + 1)").font(.title2.weight(.black))
                if feed.demo { Text("Example").font(.footnote.bold()).foregroundStyle(.yellow) }
            }
            // Lights while all is well, yellow words when something is wrong.
            if !feed.demo {
                HStack(spacing: 10) {
                    if session.autoCamera, camera.recording { light("Osmo REC", .red) }
                    if gpsGood { light("GPS", .green) }
                    if session.haldexData { light("Car", .green) }
                }
                if !session.autoCamera { light("Osmo off", .gray) } else if !camera.recording { warning("Osmo NOT filming") }
                if !gpsGood { warning(gpsText) }
                if session.carRate == 0 { warning("No car data") } else if !session.haldexData { warning("No brake or steering data") }
            }
        }
    }
    private func light(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 9, height: 9)
            Text(t).font(.footnote.bold()).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
        }
    }
    private func warning(_ t: String) -> some View {
        Label(t, systemImage: "exclamationmark.triangle.fill").font(.title3.bold()).foregroundStyle(.yellow).lineLimit(1)
    }
    private var runNumbers: some View {
        HStack(spacing: 8) { small("Predicted", predicted); small("Best run", seconds(feed.best)); small("mph", speed) }
    }
    private var predicted: String { now.gap.flatMap { g in feed.pace.map { clock($0 + g, 1) } } ?? "-" }
    private var speed: String { now.fix.map { TrackView.mph($0.speed) } ?? "-" }
    private func seconds(_ t: Double?) -> String { t.map { clock($0, 2) } ?? "-" }

    private func small(_ name: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Text(value).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(name).font(.caption.bold()).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: After the finish

    private func doneTall(_ s: CGSize) -> some View {
        VStack(spacing: 14) {
            HStack { finished; Spacer(); map.frame(width: 104, height: 104) }
            Spacer(minLength: 0)
            result(min(s.width * 0.3, 120))
            Spacer(minLength: 0)
            cones
            HStack(spacing: 8) { small("Best run", seconds(feed.best)); small("Runs", "\(feed.count)") }
            buttons
        }
    }
    private func doneWide(_ s: CGSize) -> some View {
        HStack(spacing: 16) {
            VStack(spacing: 8) { HStack { finished; Spacer() }; Spacer(minLength: 0); result(s.height * 0.32); Spacer(minLength: 0) }
                .frame(width: s.width * 0.54)
            VStack(spacing: 10) { small("Best run", seconds(feed.best)); cones; Spacer(minLength: 0); buttons }
        }
    }
    private var finished: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("FINISHED").font(.title2.weight(.black))
            Text(feed.demo ? "Example" : saved ? "Run \(feed.count) is saved" : "Saving").font(.footnote.bold()).foregroundStyle(.white.opacity(0.6))
            if session.autoCamera, !feed.demo, let t = video { Text(t).font(.footnote.bold()).foregroundStyle(.white.opacity(0.75)) }
            if let m = session.message, !feed.demo { Text(m).font(.footnote).foregroundStyle(.yellow) }
        }
    }
    /// What happens with the run's video.
    private var video: String? {
        if camera.recording { return "Osmo REC, stops in a moment" }
        if session.clips.busy { return "Osmo: getting the video" }
        guard saved, let r = session.runs.last else { return nil }
        return r.clip != nil ? "Video is on the phone" : r.cameraStart == nil ? "No video: the Osmo wasn't filming" : "Video is on the Osmo"
    }
    private var saved: Bool { feed.newest.map { abs($0 - now.time) < 0.01 } ?? false }
    private func result(_ size: CGFloat) -> some View {
        VStack(spacing: 0) {
            big(clock(now.time, 3), size)
            if let g = feed.demo || saved ? feed.change : now.gap {
                big(String(format: "%+.3f", g), size * 0.72).foregroundStyle(g < 0 ? Self.ahead : Self.behind)
                Text(g < 0 ? "NEW BEST RUN" : "behind your best run").font(.headline).foregroundStyle(.white.opacity(0.8))
            }
        }
    }
    /// Two seconds each, so they belong to the result.
    @ViewBuilder private var cones: some View {
        if !feed.demo, saved, let r = session.runs.last {
            HStack(spacing: 14) {
                Button { session.setCones(r.id, r.cones - 1) } label: { Image(systemName: "minus").frame(width: 44, height: 34) }.disabled(r.cones == 0).accessibilityLabel("One cone less")
                Text(r.cones == 0 ? "No cones hit" : "\(r.cones) \(r.cones == 1 ? "cone" : "cones"), \(clock(r.scored, 3))").font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Button { session.setCones(r.id, r.cones + 1) } label: { Image(systemName: "plus").frame(width: 44, height: 34) }.accessibilityLabel("One more cone")
            }
            .buttonStyle(.bordered).tint(.orange)
        }
    }

    // MARK: Before a run

    private func waitTall(_ s: CGSize) -> some View {
        VStack(spacing: 14) {
            sign(s.width * 0.15)
            receivers
            if let w = session.heat.warning(charging: session.charging), !feed.demo { Text(w).font(.footnote.bold()).foregroundStyle(.orange) }
            if largeMap { map } else {
                Spacer(minLength: 0)
                toBeat(min(s.width * 0.24, 100))
                Spacer(minLength: 0)
                HStack(alignment: .bottom) { small("Last run", seconds(feed.newest)); small("Runs", "\(feed.count)"); map.frame(width: 120, height: 120) }
            }
            buttons
        }
    }
    private func waitWide(_ s: CGSize) -> some View {
        HStack(spacing: 16) {
            VStack(spacing: 10) { sign(44); receivers; Spacer(minLength: 0); buttons }.frame(width: s.width * 0.58)
            if largeMap { map } else {
                VStack(spacing: 10) { toBeat(56); small("Last run", seconds(feed.newest)); map }
            }
        }
    }
    private func toBeat(_ size: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let b = feed.best {
                big(clock(b, 3), size)
                Text("Time to beat").font(.headline).foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private struct Sign { var title: String, detail: String, back: Color, ink: Color = .black }

    private var message: Sign {
        switch now.phase {
        case .noGPS(let sats):
            return Sign(title: "WAITING FOR GPS", detail: sats.map { "\($0) satellites. The Dragy needs a clear view of the sky." } ?? (gps.state == .off ? "Bluetooth is off on this iPhone." : "Nothing from the Dragy. Is it on and nearby?"), back: .yellow)
        case .firstRun:
            return Sign(title: "READY FOR RUN 1", detail: "No course yet. Just drive: this run sets the start and finish lines.", back: Self.ahead)
        case .toStart(let m):
            return Sign(title: "NOT STARTED", detail: miss ?? "The start line is \(WalkMap.feet(m)) away.", back: miss == nil ? Color(white: 0.18) : .orange, ink: miss == nil ? .white : .black)
        case .pastStart:
            return Sign(title: "NOT STARTED", detail: miss ?? "You are past the start line. Back up behind it.", back: .orange)
        case .dropped(let why):
            return Sign(title: "RUN NOT COUNTED", detail: reason(why), back: .orange)
        case .ready, .running, .finished:
            return Sign(title: "READY FOR RUN \(feed.count + 1)", detail: miss ?? "The clock starts when you go over the start line.", back: Self.ahead)
        }
    }
    private func sign(_ size: CGFloat) -> some View {
        let m = message
        return VStack(spacing: 4) {
            Text(m.title).font(.system(size: size, weight: .black, design: .rounded)).lineLimit(1).minimumScaleFactor(0.4)
            Text(m.detail).font(.callout.bold()).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.8)
            if let t = session.message, !feed.demo { Text(t).font(.footnote).multilineTextAlignment(.center) }
            if notFilming { Label("The Osmo isn't filming", systemImage: "video.slash.fill").font(.callout.bold()) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 16).padding(.horizontal, 12)
        .foregroundStyle(m.ink)
        .background(m.back, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
    private var miss: String? {
        switch now.miss {
        case .wrongWay: return "You went over the start line the wrong way. Turn around and cross it again."
        case .tooSlow: return "You went over the start line too slowly. Cross it faster than 5 mph."
        case .beside: return "You passed beside the start line. Drive through it."
        case nil: return nil
        }
    }
    private func reason(_ d: RunDetector.Drop) -> String {
        switch d {
        case .stopped: return "You stopped before the finish line."
        case .tooLong: return "No finish line for 4 minutes."
        case .tooShort: return "Too short or too slow to set up a course."
        case .noGPS: return "The GPS was gone for too long."
        }
    }

    // MARK: Receivers

    private var notFilming: Bool { !feed.demo && session.autoCamera && session.filming && !camera.recording }
    private var gpsGood: Bool { gps.state == .ready && gps.shown?.good == true }
    private var gpsText: String {
        guard gps.state == .ready else { return gps.state == .off ? "Bluetooth off" : "No Dragy" }
        guard let f = gps.shown else { return "No GPS data" }
        return f.good ? "±\(String(format: "%.1f", f.hAcc * 3.281)) ft" : "\(f.sats) satellites"
    }
    /// Will the next run be recorded, with everything? GPS, car and Osmo, each with what to fix.
    private var receivers: some View {
        HStack(spacing: 8) {
            if feed.demo {
                receiver("Example", "no real data", nil, .yellow)
            } else {
                receiver("GPS", gpsText, gps.battery.map { "\($0)%" }, gpsGood ? .green : .yellow)
                receiver("Car", session.haldexData ? "OK" : session.carRate > 0 ? "No OpenHaldex" : session.carConnected ? "No data" : "Not connected", nil, session.haldexData ? .green : .yellow)
                receiver("Osmo", osmoText, camera.status.map { "\($0.battery)%" }, osmoColor)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    private var osmoText: String {
        if !session.autoCamera { return "Off" }
        if camera.recording { return "REC" }
        if session.clips.busy { return "Sending video" }
        if camera.asleep { return "Asleep" }
        switch camera.state {
        case .ready: return camera.status?.tooHot == true ? "Too hot" : "Ready"
        case .approve: return "Accept on it"
        case .rejected: return "Refused"
        case .off: return "Bluetooth off"
        case .scanning, .connecting: return "Not connected"
        }
    }
    private var osmoColor: Color {
        if !session.autoCamera { return .gray }
        if camera.recording { return .red }
        return camera.state == .ready && camera.status?.tooHot != true || session.clips.busy || camera.asleep ? .green : .yellow
    }
    private func receiver(_ name: String, _ state: String, _ more: String?, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(c).frame(width: 10, height: 10)
                Text(name).font(.footnote.bold()).foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
                if let more { Text(more).font(.caption2.bold()).foregroundStyle(.white.opacity(0.6)) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            Text(state).font(.headline).foregroundStyle(c == .yellow ? .yellow : .white).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func clock(_ t: Double, _ digits: Int) -> String {
        t < 60 ? String(format: "%.\(digits)f", t) : String(format: "%d:%0\(digits + 3).\(digits)f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }

    // MARK: Map

    /// Small: it says that the position is right, and where the start line is. A tap makes it large, but not on course.
    @ViewBuilder private var map: some View {
        if let m = feed.map {
            let car = now.fix.map { m.point($0.lat, $0.lon) }, box = m.box(car)
            ZStack {
                CoursePicture(map: m, box: box, names: largeMap).equatable()
                CarSpot(at: car, heading: now.fix?.heading ?? 0, moving: (now.fix?.speed ?? 0) > 1, large: largeMap, box: box)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture { if now.phase != .running, now.phase != .finished { largeMap.toggle() } }
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button { feed.demo ? feed.endDemo() : (session.liveShown = false) } label: {
                Label(feed.demo ? "Close example" : "Runs and coach", systemImage: feed.demo ? "xmark" : "list.bullet").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            if !feed.demo {
                Button { askEnd = true } label: { Label("End session", systemImage: "stop.fill").frame(maxWidth: .infinity).padding(.vertical, 6) }
            }
        }
        .font(.callout.bold()).lineLimit(1).minimumScaleFactor(0.7)
        .buttonStyle(.bordered).tint(.white)
    }
}

/// From the middle to the left ahead, to the right behind, full at one second.
private struct GapBar: View {
    let gap: Double

    var body: some View {
        GeometryReader { g in
            let half = g.size.width / 2, w = half * min(1, abs(gap))
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color(white: 0.16))
                Rectangle().fill(gap < 0 ? LiveView.ahead : LiveView.behind).frame(width: w).offset(x: gap < 0 ? half - w : half)
                Rectangle().fill(.white).frame(width: 3).offset(x: half - 1.5)
            }
            .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }
}

private extension LiveMap.Box {
    func place(_ p: OverlayPoint, _ size: CGSize) -> CGPoint {
        let pad = min(24, size.width * 0.12), w = max(x1 - x0, 1), h = max(y1 - y0, 1), k = min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h)
        return CGPoint(x: (size.width - w * k) / 2 + (p.x - x0) * k, y: (size.height - h * k) / 2 + (y1 - p.y) * k)
    }
}

/// Everything that stands still. Drawn again only when the map's edges move.
private struct CoursePicture: View, Equatable {
    let map: LiveMap
    let box: LiveMap.Box
    /// Room for the names and the cones.
    let names: Bool

    var body: some View {
        Canvas { ctx, size in
            func stroke(_ p: [OverlayPoint], _ c: Color, _ w: CGFloat) {
                guard p.count > 1 else { return }
                var q = SwiftUI.Path()
                q.addLines(p.map { box.place($0, size) })
                ctx.stroke(q, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            let w: CGFloat = names ? 4 : 2
            stroke(map.line, Theme.cyan.opacity(0.75), w)
            if names { for x in map.walls { stroke(x, .orange, 4) } }
            for c in names ? map.cones : [] {
                let p = box.place(c, size)
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(.orange))
            }
            for (ends, name, color) in [(map.start, "Start", Color.green), (map.finish, "Finish", Color.white)] {
                stroke(ends, color, names ? 4 : 3)
                guard names else { continue }
                let a = box.place(ends[0], size), b = box.place(ends[1], size), low = a.y > b.y ? a : b
                ctx.draw(Text(name).font(.caption.bold()).foregroundStyle(color), at: CGPoint(x: min(max(low.x, 24), size.width - 24), y: min(low.y + 12, size.height - 10)))
            }
        }
        .accessibilityLabel("Course map")
    }
}

/// The car: an arrow while it moves, a dot while it stands, at the map's edge when it is further away.
private struct CarSpot: View {
    let at: OverlayPoint?
    let heading: Double
    let moving: Bool
    let large: Bool
    let box: LiveMap.Box

    var body: some View {
        GeometryReader { g in
            if let at {
                let p = box.place(at, g.size)
                Image(systemName: moving ? "location.north.fill" : "circle.fill")
                    .font(.system(size: (moving ? 24 : 15) * (large ? 1 : 0.7), weight: .black))
                    .foregroundStyle(Theme.pink)
                    .shadow(color: .black, radius: 2)
                    .rotationEffect(.degrees(moving ? heading : 0))
                    .position(x: min(max(p.x, 12), g.size.width - 12), y: min(max(p.y, 12), g.size.height - 12))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
