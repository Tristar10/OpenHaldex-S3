import SwiftUI

/// The page to look at between runs: what to change next, then the details.
struct TrackView: View {
    @ObservedObject var session: TrackSession
    @ObservedObject private var gps: GpsLink
    @ObservedObject private var camera: OsmoLink
    @ObservedObject private var clips: ClipFetcher
    @State private var askNewCourse = false
    @State private var csv: URL?

    init(session: TrackSession) {
        self.session = session
        gps = session.gps
        camera = session.camera
        clips = session.clips
    }

    private var focus: SavedRun? { session.runs.first { $0.id == session.selected } ?? session.runs.last }

    var body: some View {
        ThemedList {
            Section {
                Button { session.active ? session.stop() : session.start() } label: {
                    Label(session.active ? "End session" : "Start session",
                          systemImage: session.active ? "stop.circle.fill" : "flag.checkered")
                        .font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .foregroundStyle(session.active ? Theme.pink : Theme.cyan)
                if session.active {
                    Button { session.liveShown = true } label: { Label("Live page", systemImage: "gauge.with.dots.needle.67percent").font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 6) }
                }
                if session.active, camera.recording || session.filming { cameraSign }
                if session.active, let w = session.heat.warning(charging: session.charging) { Label(w, systemImage: "thermometer.sun.fill").font(.callout.bold()).foregroundStyle(.orange) }
                if session.active { status }
                if let m = session.message { Label(m, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.yellow) }
            } footer: {
                if session.active {
                    Text(session.onCourse ? "On course." : session.course == nil
                         ? "Drive your first run. It sets the start and finish lines, or walk the course first."
                         : "Ready. The next run starts by itself at the start line.")
                }
            }
            if let run = focus { result(run) }
            if !session.runs.isEmpty { CueSection(session: session); runList }
            if session.runs.isEmpty, !session.example, !session.active || session.course?.walk != nil { walkSection }
            if !session.runs.isEmpty || session.course != nil { courseLines }
            if session.runs.isEmpty, !session.active {
                Section {
                    Button("Show an example") { session.showExample() }
                    Button("Show the live page with an example") { session.live.startDemo() }
                }
            }
            if !session.active, !session.example {
                Section {
                    NavigationLink("Logs") { TrackLogsView() }
                    NavigationLink("Test the Dragy and the Osmo") { ConnectionTestView(session: session) }
                }
            }
        }
        .navigationTitle(session.example ? "Track (example)" : "Track")
        .toolbar { if session.example { Button("Close example") { session.endExample() } } }
        .confirmationDialog("Start a new course?", isPresented: $askNewCourse, titleVisibility: .visible) {
            Button("New course") { session.newCourse() }
        } message: { Text("The next run sets new lines. Runs you already have stay saved on the phone.") }
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        ValueRow("GPS", gpsText)
        if let p = gps.problem { Text(p).font(.footnote).foregroundStyle(.yellow) }
        ValueRow("Car", session.carRate > 0 ? "\(session.carRate) packets/s" : session.carConnected ? "connected, no data" : "TT-Engine not connected")
        Toggle("Dark screen when not touched", isOn: $session.darkens)
        Toggle("Record with the Osmo", isOn: Binding(get: { session.autoCamera }, set: { session.setAutoCamera($0) }))
        if session.autoCamera {
            HStack {
                Text("Camera")
                Spacer()
                if camera.recording { Circle().fill(Theme.pink).frame(width: 9, height: 9) }
                Text(clips.busy ? "sending videos" : cameraText).foregroundStyle(.secondary).monospacedDigit()
            }
            if let p = camera.problem { Text(p).font(.footnote).foregroundStyle(.yellow) }
            if OsmoWaker.proven != nil { Toggle("Sleep between runs", isOn: $session.cameraSleeps) }
            if camera.asleep { EmptyView() } else if camera.state == .ready {
                Button(camera.recording ? "Stop recording" : "Test recording") { camera.record(!camera.recording) }
            } else if camera.state == .rejected || camera.state == .approve {
                Button("Retry") { camera.retry() }
            }
        }
    }

    /// Readable at a glance from the driver's seat while pulling up to staging.
    private var cameraSign: some View {
        VStack(spacing: 4) {
            Label(camera.recording ? "OSMO IS FILMING" : "OSMO NOT FILMING", systemImage: camera.recording ? "record.circle" : "exclamationmark.triangle.fill")
                .font(.system(size: 34, weight: .black, design: .rounded)).lineLimit(1).minimumScaleFactor(0.5)
            if !camera.recording { Text(camera.asleep ? "The Osmo is asleep. Tap its screen." : camera.problem ?? (camera.state == .ready ? "Starting the camera" : "The camera isn't connected")).font(.callout.bold()) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 14)
        .foregroundStyle(camera.recording ? .white : .black)
        .listRowBackground(camera.recording ? Color(red: 0.80, green: 0.05, blue: 0.10) : Color.yellow)
    }

    private var gpsText: String {
        switch gps.state {
        case .off: return "Bluetooth off"
        case .scanning: return "searching for Dragy…"
        case .connecting: return "connecting, is it on?"
        case .ready:
            guard let f = gps.shown else { return "no position yet" }
            let charge = gps.battery.map { ", \($0)% battery" } ?? ""
            return f.good ? "\(gps.rate) Hz, ±\(String(format: "%.1f", f.hAcc * 3.281)) ft\(charge)" : "\(f.sats) satellites, waiting"
        }
    }

    private var cameraText: String {
        if camera.asleep { return "asleep" }
        switch camera.state {
        case .off: return "Bluetooth off"
        case .scanning: return "searching, is it on?"
        case .connecting: return "connecting, is it on?"
        case .approve: return "accept on the camera"
        case .rejected: return "refused"
        case .ready:
            let battery = camera.status.map { ", \($0.battery)%" } ?? ""
            return (camera.recording ? "recording" : camera.mode.isEmpty ? "ready" : camera.mode.lowercased()) + battery
        }
    }

    // MARK: Result

    @ViewBuilder private func result(_ run: SavedRun) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.time(run.time)).font(.system(size: 44, weight: .heavy, design: .rounded)).monospacedDigit()
                if run.cones > 0 { Text("+\(run.cones)").font(.title2.bold()).foregroundStyle(Theme.pink) }
                Spacer()
                if let s = session.report?.score {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(s)").font(.title.bold().monospacedDigit()).foregroundStyle(Theme.cyan)
                        Text("score").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if session.thinking && session.report == nil { ProgressView() }
            if let e = session.report?.error { Text(e).foregroundStyle(.secondary) }
            if let p = session.report?.plan?.first {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Next run, corner \(p.corner)").font(.caption.bold()).foregroundStyle(Theme.cyan)
                    Text(p.title).font(.title2.bold())
                    Text(p.how).font(.body)
                    Text(p.why + Self.cost(p.loss)).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else if session.report?.isBest == true {
                Text("Your best in every corner so far. Do it again.").font(.title3.bold())
            }
            if let r = session.report, let path = r.path, let s = r.sections { CourseMap(path: path, sections: s, marks: session.course?.walk?.marks ?? [], walls: session.course?.walk?.walls ?? []).frame(height: 260) }
            ForEach(session.report?.warnings ?? [], id: \.self) { Text($0).font(.footnote).foregroundStyle(.yellow) }
        } header: {
            SectionTitle("Run \((session.runs.firstIndex { $0.id == run.id } ?? 0) + 1)").textCase(nil)
        }
        if let g = run.staging {
            ThemedSection("Launch") {
                ValueRow("Staging to start line", "\(WalkMap.feet(g.metres)) in \(String(format: "%.2f", g.seconds)) s")
                if let rpm = g.heldRPM { ValueRow("Brake and gas held at", "\(Int((rpm / 50).rounded()) * 50) rpm") }
                ValueRow("Speed at the line", "\(Int((g.speed * 2.23694).rounded())) mph")
            }
        }
        if run.cameraStart != nil { video(run) }
        if run.clip != nil { VideoCoachSection(session: session, run: run).id(run.id) }
        if let line = session.ideal, let f = session.follow, session.selected == run.id || session.selected == nil {
            LineSection(line: line, follow: f, sections: session.report?.sections ?? [], walk: session.course?.walk)
        }
        if let w = session.course?.walk, !w.marks.isEmpty || w.walls != nil { ConeSection(run: run, runs: session.runs, walk: w) }
        if let s = session.report?.sections, (session.report?.compared ?? 0) > 1 {
            ThemedSection("Corners") {
                ForEach(s) { c in
                    HStack {
                        Text("\(c.n)").font(.callout.bold().monospacedDigit()).frame(width: 24)
                        VStack(alignment: .leading) {
                            Text(c.turn).font(.callout)
                            if let v = c.slowest, let b = c.bestSlowest {
                                Text("slowest \(Self.mph(v)) mph, best try \(Self.mph(b))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(c.isBest ? "best" : c.loss.map { String(format: "+%.2f s", max(0, $0)) } ?? "no GPS")
                            .monospacedDigit().foregroundStyle(CourseMap.color(c))
                    }
                }
            }
        }
    }

    private var walkSection: some View {
        ThemedSection("Recorded course") {
            if let w = session.course?.walk {
                WalkMap(path: w).frame(height: 220)
                ValueRow("Length", WalkMap.feet(w.length))
                if !w.marks.isEmpty { ValueRow("Cones", "\(w.marks.count)") }
                if let n = w.walls?.count { ValueRow("Walls", "\(n)") }
            }
            if !session.active {
                NavigationLink(session.course?.walk == nil ? "Record course" : "Notes, or record again") { WalkView(session: session, walk: session.walk) }
            }
        }
    }

    private func video(_ run: SavedRun) -> some View {
        ThemedSection("Video") {
            if let v = session.video(run) {
                RunVideo(session: session, run: run, name: "Run \((session.runs.firstIndex { $0.id == run.id } ?? 0) + 1)", url: v.url)
            }
            ClipProgress(clips: clips)
            Toggle("Full quality after each run", isOn: $session.fullQuality)
            if !clips.busy, run.clip != nil, session.fullVideo(run) == nil {
                Button("Get the full quality of this run") { session.getFullVideo(run.id) }.disabled(!session.canGetClips)
            }
            if !clips.busy, run.clip == nil {
                Button(clips.phase == .idle ? "Get videos from the Osmo" : "Try again") { session.getClips() }
                    .disabled(session.onCourse || camera.recording)
            }
        }
    }

    private var runList: some View {
        ThemedSection("Runs") {
            ForEach(Array(session.runs.enumerated()), id: \.element.id) { i, r in
                VStack(spacing: 8) {
                    Button { session.selected = r.id; session.refreshReport() } label: {
                        HStack {
                            Image(systemName: r.id == focus?.id ? "largecircle.fill.circle" : "circle").foregroundStyle(Theme.cyan)
                            Text("Run \(i + 1)")
                            if r.skip { Text("left out").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text(Self.time(r.time)).monospacedDigit().bold()
                        }
                    }
                    .foregroundStyle(.primary)
                    if r.id == focus?.id {
                        Stepper("Cones: \(r.cones)", value: Binding(get: { r.cones }, set: { session.setCones(r.id, $0) }), in: 0...30)
                        HStack {
                            Button(r.skip ? "Use again" : "Leave out") { session.toggleSkip(r.id) }
                            Spacer()
                            if let csv { ShareLink("CSV", item: csv) }
                        }
                        .buttonStyle(.borderless)
                        .task(id: "\(r.id) \(r.start) \(r.finish)") { csv = session.csv(r) }
                    }
                }
                .swipeActions { Button("Delete", role: .destructive) { session.delete(r.id) } }
            }
        }
    }

    private var courseLines: some View {
        Section {
            lineRow("Start line", start: true)
            lineRow("Finish line", start: false)
            Button("New course") { askNewCourse = true }
        } header: {
            SectionTitle("Course").textCase(nil)
        } footer: {
            Text((session.course?.walk == nil ? "The lines are a guess from your first run." : "The lines are where you stood on your walk.") + " If times are off by the same amount on every run, move a line toward where the timing lights stand. Every run is timed again.")
        }
    }

    private func lineRow(_ title: String, start: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button("10 ft back") { session.moveLine(start: start, by: -3.048) }
            Button("10 ft on") { session.moveLine(start: start, by: 3.048) }
        }
        .buttonStyle(.bordered)
    }

    static func time(_ t: Double) -> String {
        t < 60 ? String(format: "%.3f", t) : String(format: "%d:%06.3f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }
    static func mph(_ v: Double) -> String { String(format: "%.0f", v * 2.23694) }
    static func cost(_ s: Double?) -> String { s.map { String(format: " Cost: %.2f s.", $0) } ?? "" }
}

/// The driven line, pink where time was lost and cyan where the run matched the
/// best try, with the corner numbers from the list.
struct CourseMap: View {
    let path: CoachReport.Path
    let sections: [CoachReport.Section]
    var marks: [CourseMark] = []
    var walls: [ConeWall] = []

    static func color(_ s: CoachReport.Section) -> Color {
        guard let l = s.loss else { return .gray }
        return l >= 0.06 ? Theme.pink : Theme.cyan
    }

    var body: some View {
        Canvas { ctx, size in
            guard path.x.count > 1, path.x.count == path.y.count,
                  let x0 = path.x.min(), let x1 = path.x.max(), let y0 = path.y.min(), let y1 = path.y.max() else { return }
            let pad = 22.0, w = max(x1 - x0, 1), h = max(y1 - y0, 1)
            let k = min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h)
            let left = (size.width - w * k) / 2, top = (size.height - h * k) / 2
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: left + (x - x0) * k, y: top + (y1 - y) * k) }
            for s in sections {
                let a = max(0, s.from), b = min(path.x.count - 1, s.to)
                guard b > a else { continue }
                var p = SwiftUI.Path()
                p.move(to: at(path.x[a], path.y[a]))
                for i in (a + 1)...b { p.addLine(to: at(path.x[i], path.y[i])) }
                ctx.stroke(p, with: .color(Self.color(s)), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            let origin = Gate(lat: path.lat, lon: path.lon, heading: 0)
            let cones = marks.map { m -> CGPoint in
                let p = origin.position(GPSFix(time: 0, lat: m.lat, lon: m.lon, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
                return at(p.across, p.along)
            }
            for w in walls {
                var q = SwiftUI.Path()
                q.addLines(zip(w.lat, w.lon).map { a, b in
                    let p = origin.position(GPSFix(time: 0, lat: a, lon: b, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
                    return at(p.across, p.along)
                })
                ctx.stroke(q, with: .color(.orange), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            // Small when they are close together, or they hide the line.
            let r = zip(cones, cones.dropFirst()).contains { hypot($1.x - $0.x, $1.y - $0.y) < 12 } ? 1.5 : 4.0
            for c in cones {
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(.orange))
            }
            for s in sections {
                let c = at(s.x, s.y)
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: c.x - 10, y: c.y - 10, width: 20, height: 20)), with: .color(Theme.navy))
                ctx.draw(Text("\(s.n)").font(.caption.bold()).foregroundStyle(.white), at: c)
            }
            ctx.draw(Text("Start").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: at(path.x[0], path.y[0]).x, y: at(path.x[0], path.y[0]).y + 12))
        }
        .accessibilityLabel("Course map. Corners where time was lost: " +
                            sections.filter { ($0.loss ?? 0) >= 0.06 }.map { "\($0.n)" }.joined(separator: ", "))
    }
}
