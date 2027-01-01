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
    /// Walking along a wall, between its two taps.
    @Published private(set) var inWall = false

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
        inWall = false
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
        message = nil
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

    func atStart() { answer(fresh && walk.setStart()) { stage = .walking; inWall = false } }
    func cone(_ kind: ConeKind) { answer(fresh && walk.addMark(kind)) { path = walk.path() } }
    /// At the first cone of a wall, and again at its last one.
    func wall() { answer(fresh && walk.wallTap()) { inWall = walk.inWall; path = walk.path() } }
    func undoWall() { walk.removeWall(); inWall = false; path = walk.path() }
    func atFinish() {
        guard !walk.inWall else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            message = "The last wall has no end yet. Tap End wall at its last cone, or undo the wall."
            return
        }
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
    func kind(_ i: Int, _ k: ConeKind) { walk.kind(i, k); path = walk.path() }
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
                // On top: below the buttons it is behind the tab bar.
                if let m = walk.message { Text(m).font(.callout).foregroundStyle(.yellow) }
                switch walk.stage {
                case .off:
                    big(session.course?.walk == nil ? "Record course" : "Record again", "record.circle") { walk.begin() }
                case .atStart:
                    dragy
                    big("I'm at the start", "flag") { walk.atStart() }
                case .walking:
                    dragy
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Record cone \((walk.path?.marks.count ?? 0) + 1)").font(.headline)
                        HStack(spacing: 8) { ForEach(ConeKind.allCases, id: \.self) { coneButton($0) } }
                    }
                    .padding(.vertical, 4)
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
                    big(walk.inWall ? "End wall \(walls)" : "Start wall \(walls + 1)", walk.inWall ? "stop.circle" : "point.topleft.down.to.point.bottomright.curvepath") { walk.wall() }
                    if walls > 0 {
                        if walk.inWall { Text("Walk along the wall to its last cone, the Dragy over the cones.").font(.callout).foregroundStyle(.orange) }
                        Button("Undo wall \(walls)") { walk.undoWall() }
                    }
                    big("I'm at the finish", "flag.checkered") { walk.atFinish() }
                }
                if walk.stage != .off { Button("Stop without saving", role: .destructive) { walk.cancel() } }
            } footer: { Text(help) }

            if let p = walk.path ?? (walk.stage == .off ? session.course?.walk : nil) {
                ThemedSection("Course") {
                    WalkMap(path: p).frame(height: 260)
                    ValueRow("Length", WalkMap.feet(p.length))
                    ForEach(Array((p.walls ?? []).enumerated()), id: \.offset) { i, w in ValueRow("Wall \(i + 1)", WalkMap.feet(w.length)) }
                }
                if !p.marks.isEmpty {
                    let spacings = p.spacings
                    Section {
                        ForEach(Array(p.marks.enumerated()), id: \.element.id) { i, m in
                            HStack {
                                Text("\(i + 1)").font(.callout.bold().monospacedDigit()).foregroundStyle(.orange).frame(width: 24)
                                Menu {
                                    ForEach(ConeKind.allCases, id: \.self) { k in Button(k.title) { walk.stage == .off ? session.setKind(m, k) : walk.kind(i, k) } }
                                } label: {
                                    Text(m.kind?.title ?? "Type").font(.callout.bold()).foregroundStyle(m.kind == nil ? Color.secondary : Theme.cyan).frame(width: 62, alignment: .leading)
                                }
                                .accessibilityLabel("Cone \(i + 1): \(m.kind?.title ?? "no type")")
                                TextField("Note", text: Binding(get: { m.note }, set: { walk.stage == .off ? session.setNote(m, $0) : walk.note(i, $0) }))
                                if let s = spacings[i] { SpacingText(spacing: s).font(.callout.monospacedDigit()) }
                            }
                            .swipeActions { if walk.stage != .off { Button("Delete", role: .destructive) { walk.removeMark(i) } } }
                        }
                    } header: { SectionTitle("Cones").textCase(nil) } footer: {
                        Text("The distance is from the cone before, in a straight line. Left and right are the side of the car the cone has to be on. Tap the type to change it. Tap a note and use the keyboard's microphone to say it.")
                    }
                }
            }
        }
        .navigationTitle("Record course")
    }

    private var walls: Int { walk.path?.walls?.count ?? 0 }

    private var help: String {
        switch walk.stage {
        case .off: return "Take the Dragy along. The screen stays on, and locking the phone is fine too."
        case .atStart: return "Stand between the start lights with the Dragy, then tap."
        case .walking: return "Record every cone with a pointer and every slalom cone: set the Dragy on the standing cone and tap Left if it has to be on the left of the car, Right if on the right, or Slalom. The phone buzzes when it has it. For a row of cones that forms a wall, tap at its first and last cone and walk along it in between. At the finish, stand between the lights."
        }
    }

    private func big(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.title2.bold()).frame(maxWidth: .infinity).padding(.vertical, 16)
        }
        .foregroundStyle(Theme.cyan)
    }

    /// One tap records the cone and what it is.
    private func coneButton(_ k: ConeKind) -> some View {
        Button { walk.cone(k) } label: {
            VStack(spacing: 6) {
                Image(systemName: k == .left ? "arrow.left" : k == .right ? "arrow.right" : "arrow.left.arrow.right").font(.title.bold())
                Text(k.title).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 18)
            .background(Theme.blue.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        }
        // Or the list takes a tap anywhere in the row for all three.
        .buttonStyle(.borderless)
        .foregroundStyle(.white)
        .accessibilityLabel(k.side == nil ? "Record slalom cone" : "Record cone on the \(k.title.lowercased())")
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

extension ConeKind {
    var title: String { rawValue.capitalized }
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
            let line = zip(path.lat, path.lon).map(flat), cones = path.marks.map { flat($0.lat, $0.lon) }
            let walls = (path.walls ?? []).map { zip($0.lat, $0.lon).map(flat) }, all = line + cones + walls.flatMap { $0 }
            let x0 = all.map(\.x).min()!, x1 = all.map(\.x).max()!, y0 = all.map(\.y).min()!, y1 = all.map(\.y).max()!
            let pad = 22.0, w = max(x1 - x0, 1), h = max(y1 - y0, 1)
            let k = min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h)
            func at(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (size.width - w * k) / 2 + (p.x - x0) * k, y: (size.height - h * k) / 2 + (p.y - y0) * k)
            }
            var p = SwiftUI.Path()
            p.addLines(line.map(at))
            ctx.stroke(p, with: .color(Theme.cyan), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            for w in walls {
                var q = SwiftUI.Path()
                q.addLines(w.map(at))
                ctx.stroke(q, with: .color(.orange), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            // Numbers sit on the cones while they fit. On a long course only every 2nd, 5th or 10th
            // cone has its number, beside the path.
            let dots = cones.map(at)
            func gap(_ step: Int) -> Double {
                let shown = dots.indices.filter { ($0 + 1) % step == 0 }.map { dots[$0] }
                return zip(shown, shown.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }.min() ?? .infinity
            }
            let onCone = gap(1) >= 12, r = gap(1) >= 18 ? 9.0 : onCone ? 6.0 : 3.0
            let step = onCone ? 1 : [2, 5].first { gap($0) >= 15 } ?? 10
            for q in dots {
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)), with: .color(.orange))
            }
            var placed: [CGPoint] = []
            for (i, q) in dots.enumerated() where (i + 1) % step == 0 {
                if onCone {
                    ctx.draw(Text("\(i + 1)").font(.system(size: r + 2, weight: .bold)).foregroundStyle(.black), at: q)
                } else {
                    let a = dots[max(i - 1, 0)], b = dots[min(i + 1, dots.count - 1)], d = max(hypot(b.x - a.x, b.y - a.y), 0.1)
                    // On the side of the path with more room, and clear of the numbers before it.
                    let sides = [14.0, -14.0].map { CGPoint(x: q.x - (b.y - a.y) / d * $0, y: q.y + (b.x - a.x) / d * $0) }
                    func room(_ p: CGPoint) -> Double {
                        let taken = placed.contains { abs($0.x - p.x) < 20 && abs($0.y - p.y) < 14 }
                        return dots.map { hypot($0.x - p.x, $0.y - p.y) }.sorted().prefix(5).reduce(taken ? -1000 : 0, +)
                    }
                    let spot = room(sides[0]) >= room(sides[1]) ? sides[0] : sides[1]
                    placed.append(spot)
                    ctx.draw(Text("\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(.orange), at: spot)
                }
            }
            let start = at(line[0]), finish = at(line[line.count - 1])
            for (name, q, other) in [("Start", start, finish), ("Finish", finish, start)] {
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)), with: .color(.white))
                ctx.draw(Text(name).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: q.x, y: q.y + (q.y < other.y ? -13 : 13)))
            }
        }
        .accessibilityLabel("Map of the walked course, \(Self.feet(path.length)), \(path.marks.count) cones, \(path.walls?.count ?? 0) walls")
    }
}
