import SwiftUI

/// What the live page shows, apart from the session: it changes ten times a second, and only
/// this page should be drawn again for that.
@MainActor
final class LiveFeed: ObservableObject {
    @Published private(set) var now = LiveRun()
    @Published private(set) var map: LiveMap?
    /// Playing the example instead of a session.
    @Published private(set) var demo = false
    private(set) var best: Double?, newest: Double?, count = 0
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
        let best = runs.filter { !$0.skip }.min { $0.time < $1.time }
        live.against(best)
        self.best = best?.time
        newest = runs.last?.time
        count = runs.count
        let m = LiveMap(course, run: best ?? runs.last)
        if map != m { map = m }
    }
    func push(_ f: GPSFix, _ d: RunDetector, _ e: RunDetector.Event?) {
        heard = Date()
        let was = live.phase
        live.push(f, d, e)
        guard e != nil || f.time - sent >= 0.095 || f.time < sent || !Self.same(was, live.phase) else { return }
        sent = f.time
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

/// The whole screen during a session: is a run on, the time, the gap to the best run and where the car is.
struct LiveView: View {
    @ObservedObject var session: TrackSession
    @ObservedObject private var feed: LiveFeed
    @ObservedObject private var gps: GpsLink
    @ObservedObject private var camera: OsmoLink
    @State private var askEnd = false

    init(session: TrackSession) {
        self.session = session
        feed = session.live
        gps = session.gps
        camera = session.camera
    }

    private var now: LiveRun { feed.now }

    var body: some View {
        if feed.demo || session.active && session.liveShown {
            GeometryReader { g in
                Group {
                    if g.size.width > g.size.height {
                        HStack(spacing: 12) {
                            ScrollView { VStack(spacing: 10) { chips; status; numbers(60); tiles; buttons } }
                                .scrollBounceBehavior(.basedOnSize)
                                .frame(width: g.size.width * 0.5)
                            map
                        }
                    } else {
                        VStack(spacing: 12) { chips; status; numbers(84); tiles; map; buttons }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
            .foregroundStyle(.white)
            .background(Theme.navy.ignoresSafeArea())
            .confirmationDialog("End the session?", isPresented: $askEnd, titleVisibility: .visible) {
                Button("End session", role: .destructive) { session.stop() }
            } message: { Text("Runs already recorded are saved.") }
        }
    }

    // MARK: Receivers

    private var chips: some View {
        HStack(spacing: 8) {
            if feed.demo {
                chip("Example, no real data", .yellow)
            } else {
                chip(gpsText, gpsGood ? .green : .yellow)
                chip(session.carRate > 0 ? "Car" : "No car data", session.carRate > 0 ? .green : .yellow)
                if session.autoCamera {
                    chip(camera.recording ? "Osmo REC" : session.clips.busy ? "Osmo: video" : camera.asleep ? "Osmo asleep" : camera.state == .ready ? "Osmo" : "No Osmo",
                         camera.recording ? .red : camera.state == .ready || session.clips.busy || camera.asleep ? .green : .yellow)
                }
            }
            Spacer(minLength: 0)
        }
    }
    private func chip(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(c).frame(width: 9, height: 9)
            Text(t).font(.footnote.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.card, in: Capsule())
    }
    private var gpsGood: Bool { gps.state == .ready && gps.shown?.good == true }
    private var gpsText: String {
        guard gps.state == .ready else { return gps.state == .off ? "Bluetooth off" : "No Dragy" }
        guard let f = gps.shown else { return "GPS: nothing" }
        return f.good ? "GPS ±\(String(format: "%.1f", f.hAcc * 3.281)) ft, \(gps.rate) Hz" : "GPS: \(f.sats) satellites"
    }

    // MARK: Status

    private struct Sign { var title: String, detail: String, back: Color, ink: Color = .white }

    private var sign: Sign {
        let n = feed.count + 1
        switch now.phase {
        case .noGPS(let sats):
            return Sign(title: "WAITING FOR GPS", detail: sats.map { "\($0) satellites. The Dragy needs a clear view of the sky." } ?? "Nothing from the Dragy. Is it on and nearby?",
                        back: .yellow, ink: .black)
        case .firstRun:
            return Sign(title: "READY FOR RUN 1", detail: "No course yet. Just drive: this run sets the start and finish lines.", back: Theme.blue)
        case .toStart(let m):
            return Sign(title: "NOT STARTED", detail: miss ?? "Drive to the start line, \(WalkMap.feet(m)) away.", back: Theme.navyHigh)
        case .pastStart:
            return Sign(title: "NOT STARTED", detail: miss ?? "You are past the start line. Back up behind it.", back: .orange, ink: .black)
        case .ready:
            return Sign(title: "READY FOR RUN \(n)", detail: miss ?? "The clock starts when you go over the start line.", back: Theme.blue)
        case .running:
            return Sign(title: "RUN \(n) STARTED", detail: session.course == nil && !feed.demo ? "It ends when you stop." : "It ends at the finish line.", back: Color(red: 0.05, green: 0.60, blue: 0.25))
        case .finished:
            return Sign(title: "RUN FINISHED", detail: feed.demo ? "In a session it is saved by itself." : feed.newest.map { abs($0 - now.time) < 0.01 } == true ? "Run \(feed.count) is saved." : "Saving.", back: .white, ink: Theme.navy)
        case .dropped(let why):
            return Sign(title: "RUN NOT COUNTED", detail: reason(why), back: .orange, ink: .black)
        }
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

    private var status: some View {
        let s = sign
        return VStack(spacing: 4) {
            Text(s.title).font(.system(size: 34, weight: .black, design: .rounded)).lineLimit(1).minimumScaleFactor(0.5)
            Text(s.detail).font(.callout.bold()).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
            if let m = session.message, !feed.demo { Text(m).font(.footnote).multilineTextAlignment(.center) }
            if session.autoCamera, session.filming, !camera.recording, !feed.demo {
                Label("The Osmo isn't filming", systemImage: "video.slash.fill").font(.callout.bold())
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12).padding(.horizontal, 10)
        .foregroundStyle(s.ink)
        .background(s.back, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    // MARK: Numbers

    private var hasTime: Bool { now.phase == .running || now.phase == .finished }

    private func numbers(_ size: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(hasTime ? clock(now.time, now.phase == .finished ? 3 : 1) : "0.0")
                .font(.system(size: size, weight: .heavy, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                .foregroundStyle(hasTime ? .white : .white.opacity(0.25))
            if hasTime, let g = now.gap {
                Text(String(format: now.phase == .finished ? "%+.3f" : "%+.1f", g))
                    .font(.system(size: size * 0.6, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundStyle(g <= 0 ? Color(red: 0.25, green: 0.95, blue: 0.55) : Theme.pink)
                Text(g <= 0 ? "ahead of your best run" : "behind your best run").font(.footnote.bold()).foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity)
    }
    private func clock(_ t: Double, _ digits: Int) -> String {
        t < 60 ? String(format: "%.\(digits)f", t) : String(format: "%d:%0\(digits + 3).\(digits)f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }

    private var tiles: some View {
        HStack(spacing: 8) {
            tile("Speed", now.fix.map { "\(TrackView.mph($0.speed))" } ?? "-", "mph")
            tile("Last run", feed.newest.map { clock($0, 2) } ?? "-", "s")
            tile("Best run", feed.best.map { clock($0, 2) } ?? "-", "s")
        }
    }
    private func tile(_ name: String, _ value: String, _ unit: String) -> some View {
        VStack(spacing: 2) {
            Text(name).font(.caption.bold()).foregroundStyle(.white.opacity(0.65))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                Text(unit).font(.caption).foregroundStyle(.white.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Map

    private var map: some View {
        ZStack {
            if let m = feed.map {
                let car = now.fix.map { m.point($0.lat, $0.lon) }, box = m.box(car)
                CoursePicture(map: m, box: box).equatable()
                CarSpot(at: car, heading: now.fix?.heading ?? 0, moving: (now.fix?.speed ?? 0) > 1, box: box)
            } else {
                Text("The map shows up after your first run, or after a course walk.").font(.callout).multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.6)).padding(20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button { feed.demo ? feed.endDemo() : (session.liveShown = false) } label: {
                Label(feed.demo ? "Close example" : "Runs and coach", systemImage: feed.demo ? "xmark" : "list.bullet").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .tint(Theme.blue)
            if !feed.demo {
                Button { askEnd = true } label: { Label("End session", systemImage: "stop.fill").frame(maxWidth: .infinity).padding(.vertical, 6) }
                    .tint(Theme.pink.opacity(0.7))
            }
        }
        .font(.callout.bold()).lineLimit(1).minimumScaleFactor(0.8)
        .buttonStyle(.borderedProminent)
    }
}

private extension LiveMap.Box {
    func place(_ p: OverlayPoint, _ size: CGSize) -> CGPoint {
        let pad = 24.0, w = max(x1 - x0, 1), h = max(y1 - y0, 1), k = min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h)
        return CGPoint(x: (size.width - w * k) / 2 + (p.x - x0) * k, y: (size.height - h * k) / 2 + (y1 - p.y) * k)
    }
}

/// Everything that stands still. Drawn again only when the map's edges move.
private struct CoursePicture: View, Equatable {
    let map: LiveMap
    let box: LiveMap.Box

    var body: some View {
        Canvas { ctx, size in
            func stroke(_ p: [OverlayPoint], _ c: Color, _ w: CGFloat) {
                guard p.count > 1 else { return }
                var q = SwiftUI.Path()
                q.addLines(p.map { box.place($0, size) })
                ctx.stroke(q, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            stroke(map.line, Theme.cyan.opacity(0.75), 4)
            for w in map.walls { stroke(w, .orange, 4) }
            for c in map.cones {
                let p = box.place(c, size)
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(.orange))
            }
            for (ends, name, color) in [(map.start, "Start", Color.green), (map.finish, "Finish", Color.white)] {
                stroke(ends, color, 4)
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
    let box: LiveMap.Box

    var body: some View {
        GeometryReader { g in
            if let at {
                let p = box.place(at, g.size)
                Image(systemName: moving ? "location.north.fill" : "circle.fill")
                    .font(.system(size: moving ? 24 : 15, weight: .black))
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
