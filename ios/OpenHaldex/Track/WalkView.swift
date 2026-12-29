import SwiftUI

/// Course record mode: the Dragy in hand, a tap at the start, at each cone and at the finish.
@MainActor
final class WalkSession: ObservableObject {
    enum Stage: Equatable { case off, atStart, walking }

    @Published private(set) var stage = Stage.off
    /// How far the position wandered in the last second, in metres.
    @Published private(set) var drift: Double?
    @Published private(set) var path: WalkedPath?
    @Published private(set) var message: String?

    private let gps: GpsLink
    private let done: (Course, WalkRecord) -> Void
    private var walk = CourseWalk()
    private var ticker: Task<Void, Never>?
    private var receivedAt = Date.distantPast
    private var shownAt = Date.distantPast

    init(gps: GpsLink, done: @escaping (Course, WalkRecord) -> Void) {
        self.gps = gps
        self.done = done
    }

    func begin() {
        guard stage == .off else { return }
        walk = CourseWalk()
        path = nil
        message = nil
        drift = nil
        receivedAt = .distantPast
        stage = .atStart
        UIApplication.shared.isIdleTimerDisabled = true
        gps.start()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.fresh { self.drift = nil }
                if self.stage == .walking { self.path = self.walk.path() }
            }
        }
    }

    /// Before a session starts, too; the session takes over the Dragy.
    func cancel() {
        guard stage != .off else { return }
        stage = .off
        drift = nil
        path = nil
        ticker?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        gps.stop()
    }

    func received(_ f: GPSFix) {
        guard stage != .off, f.good else { return }
        walk.push(f)
        receivedAt = Date()
        if receivedAt.timeIntervalSince(shownAt) > 0.2 { shownAt = receivedAt; drift = walk.drift }
    }

    func atStart() { answer(fresh && walk.setStart()) { stage = .walking } }
    func cone() { answer(fresh && walk.addMark()) { path = walk.path() } }
    func atFinish() {
        guard fresh, let p = walk.path() else { return answer(false) {} }
        guard let c = CourseWalk.course(p, id: "course_\(Int(Date().timeIntervalSince1970))") else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            message = "That is only \(WalkMap.feet(p.length)) from the start. Walk on to the finish, then tap."
            return
        }
        answer(true) {}
        done(c, WalkRecord(course: c.id, fixes: walk.fixes))
        cancel()
    }

    /// An old position would put the cone where the person was before.
    private var fresh: Bool { Date().timeIntervalSince(receivedAt) < 1 }

    private func answer(_ ok: Bool, _ then: () -> Void) {
        UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error)
        message = ok ? nil : "Not recorded: the Dragy gave no position just now. Is it on, with a view of the sky? Tap again."
        if ok { then() }
    }

    func note(_ i: Int, _ text: String) { walk.note(i, text); path = walk.path() }
    func removeMark(_ i: Int) { walk.removeMark(i); path = walk.path() }
}

struct WalkView: View {
    @ObservedObject var session: TrackSession
    @ObservedObject var walk: WalkSession
    @ObservedObject private var gps: GpsLink

    init(session: TrackSession, walk: WalkSession) {
        self.session = session
        self.walk = walk
        gps = session.gps
    }

    var body: some View {
        ThemedList {
            Section {
                switch walk.stage {
                case .off:
                    big(session.course?.walk == nil ? "Record course" : "Record again", "record.circle") { walk.begin() }
                case .atStart:
                    dragy
                    big("I'm at the start", "flag") { walk.atStart() }
                case .walking:
                    dragy
                    big("Record cone \((walk.path?.marks.count ?? 0) + 1)", "cone") { walk.cone() }
                    if let n = walk.path?.marks.count, n > 0 {
                        if let s = walk.path?.spacings.last ?? nil {
                            HStack {
                                Text("Cone \(n - 1) to \(n)")
                                Spacer()
                                SpacingText(spacing: s).font(.title3.bold().monospacedDigit())
                            }
                        }
                        Button("Undo cone \(n)") { walk.removeMark(n - 1) }
                    }
                    big("I'm at the finish", "flag.checkered") { walk.atFinish() }
                }
                if let m = walk.message { Text(m).font(.callout).foregroundStyle(.yellow) }
                if walk.stage != .off { Button("Stop without saving", role: .destructive) { walk.cancel() } }
            } footer: { Text(help) }

            if let p = walk.path ?? (walk.stage == .off ? session.course?.walk : nil) {
                ThemedSection("Course") {
                    WalkMap(path: p).frame(height: 260)
                    ValueRow("Length", WalkMap.feet(p.length))
                }
                if !p.marks.isEmpty {
                    let spacings = p.spacings
                    Section {
                        ForEach(Array(p.marks.enumerated()), id: \.element.id) { i, m in
                            HStack {
                                Text("\(i + 1)").font(.callout.bold().monospacedDigit()).foregroundStyle(.orange).frame(width: 24)
                                TextField("Note", text: Binding(get: { m.note }, set: { walk.stage == .off ? session.setNote(m, $0) : walk.note(i, $0) }))
                                if let s = spacings[i] { SpacingText(spacing: s).font(.callout.monospacedDigit()) }
                            }
                            .swipeActions { if walk.stage != .off { Button("Delete", role: .destructive) { walk.removeMark(i) } } }
                        }
                    } header: { SectionTitle("Cones").textCase(nil) } footer: {
                        Text("The distance is from the cone before, in a straight line. Tap a note and use the keyboard's microphone to say it.")
                    }
                }
            }
        }
        .navigationTitle("Record course")
    }

    private var help: String {
        switch walk.stage {
        case .off: return "Take the Dragy along. The screen stays on, and locking the phone is fine too."
        case .atStart: return "Stand between the start lights with the Dragy, then tap."
        case .walking: return "Record every cone with a pointer and every slalom cone: set the Dragy on the standing cone and tap. The phone buzzes when it has it. At the finish, stand between the lights."
        }
    }

    private func big(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if icon == "cone" { Text(title) } else { Label(title, systemImage: icon) }
            }
            .font(.title2.bold()).frame(maxWidth: .infinity).padding(.vertical, 16)
        }
        .foregroundStyle(Theme.cyan)
    }

    @ViewBuilder private var dragy: some View {
        ValueRow("Dragy", gps.state == .off ? "Bluetooth off" : gps.state != .ready ? "searching, is it on?"
                 : gps.shown.map { $0.good ? "within \(WalkMap.feet($0.hAcc))" : "\($0.sats) satellites, waiting" } ?? "no position yet")
        HStack {
            Text("Drift")
            Spacer()
            Text(walk.drift.map { $0 > 0.5 ? "moving" : "\(Int(($0 * 100).rounded())) cm" } ?? "no position")
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(walk.drift.map { $0 <= 0.05 ? Color.green : $0 <= 0.5 ? .yellow : .secondary } ?? Color.secondary)
        }
    }
}

/// "58 ft, 4 ft tighter"
struct SpacingText: View {
    let spacing: WalkedPath.Spacing

    private static func feet(_ m: Double) -> String { "\(Int((m * 3.281).rounded())) ft" }

    var body: some View {
        VStack(alignment: .trailing) {
            Text(Self.feet(spacing.metres))
            if let c = spacing.change {
                Text("\(Self.feet(abs(c))) \(c < 0 ? "tighter" : "wider")").foregroundStyle(c < 0 ? Theme.pink : .green)
            }
        }
    }
}

/// The walked path from above, with the lines and the numbered cones.
struct WalkMap: View {
    let path: WalkedPath

    static func feet(_ m: Double) -> String {
        let f = m * 3.281
        return f < 10 ? String(format: "%.1f ft", f) : "\(Int(f.rounded()).formatted()) ft"
    }

    var body: some View {
        Canvas { ctx, size in
            guard path.lat.count > 1 else { return }
            let origin = Gate(lat: path.lat[0], lon: path.lon[0], heading: 0)
            func flat(_ lat: Double, _ lon: Double) -> CGPoint {
                let p = origin.position(GPSFix(time: 0, lat: lat, lon: lon, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
                return CGPoint(x: p.across, y: -p.along)
            }
            let line = zip(path.lat, path.lon).map(flat), cones = path.marks.map { flat($0.lat, $0.lon) }, all = line + cones
            let x0 = all.map(\.x).min()!, x1 = all.map(\.x).max()!, y0 = all.map(\.y).min()!, y1 = all.map(\.y).max()!
            let pad = 22.0, w = max(x1 - x0, 1), h = max(y1 - y0, 1)
            let k = min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h)
            func at(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (size.width - w * k) / 2 + (p.x - x0) * k, y: (size.height - h * k) / 2 + (p.y - y0) * k)
            }
            var p = SwiftUI.Path()
            p.addLines(line.map(at))
            ctx.stroke(p, with: .color(Theme.cyan), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            let r = cones.count > 15 ? 6.0 : 9.0
            for (i, c) in cones.enumerated() {
                let q = at(c)
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)), with: .color(.orange))
                ctx.draw(Text("\(i + 1)").font(.system(size: r + 2, weight: .bold)).foregroundStyle(.black), at: q)
            }
            for (name, q) in [("Start", at(line[0])), ("Finish", at(line[line.count - 1]))] {
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)), with: .color(.white))
                ctx.draw(Text(name).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: q.x, y: q.y + 13))
            }
        }
        .accessibilityLabel("Map of the walked course, \(Self.feet(path.length)), \(path.marks.count) cones")
    }
}
