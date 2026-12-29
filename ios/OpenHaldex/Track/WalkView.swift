import SwiftUI

/// The course walk: the Dragy in hand, a tap at the start, at key cones and at the finish.
@MainActor
final class WalkSession: ObservableObject {
    enum Spot: String { case start, cone, finish }
    enum Stage: Equatable { case off, atStart, walking }

    @Published private(set) var stage = Stage.off
    /// Holding still for a moment at this spot.
    @Published private(set) var holding: Spot?
    @Published private(set) var path: WalkedPath?
    @Published private(set) var message: String?

    private let gps: GpsLink
    private let done: (Course) -> Void
    private var walk = CourseWalk()
    private var ticker: Task<Void, Never>?
    private static let holdSeconds = 2.0

    init(gps: GpsLink, done: @escaping (Course) -> Void) {
        self.gps = gps
        self.done = done
    }

    func begin() {
        guard stage == .off else { return }
        walk = CourseWalk()
        path = nil
        message = nil
        holding = nil
        stage = .atStart
        gps.start()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.stage == .walking { self.path = self.walk.path() }
            }
        }
    }

    /// Before a session starts, too; the session takes over the Dragy.
    func cancel() {
        guard stage != .off else { return }
        stage = .off
        holding = nil
        path = nil
        ticker?.cancel()
        gps.stop()
    }

    func received(_ f: GPSFix) { if stage != .off { walk.push(f) } }

    func tap(_ s: Spot) {
        guard holding == nil, stage != .off else { return }
        holding = s
        message = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let from = walk.fixes.count
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.holdSeconds * 1e9))
            guard let self, self.holding == s, self.stage != .off else { return }
            self.holding = nil
            let ok = self.settle(s, from: from)
            UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error)
        }
    }

    private func settle(_ s: Spot, from: Int) -> Bool {
        let noPosition = "The Dragy gave no position just now. Is it on, with a view of the sky? Tap again."
        switch s {
        case .start:
            guard walk.setStart(heldFrom: from) else { message = noPosition; return false }
            stage = .walking
        case .cone:
            guard walk.addMark(heldFrom: from) else { message = noPosition; return false }
            path = walk.path()
        case .finish:
            guard let p = walk.path(finishHeldFrom: from) else { message = noPosition; return false }
            guard let c = CourseWalk.course(p, id: "course_\(Int(Date().timeIntervalSince1970))") else {
                message = "That is only \(WalkMap.feet(p.length)) from the start. Walk on to the finish, then tap."
                return false
            }
            done(c)
            cancel()
        }
        return true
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
                    big(session.course?.walk == nil ? "Start the walk" : "Walk again", "figure.walk") { walk.begin() }
                case .atStart:
                    dragy
                    big("I'm at the start", "flag") { walk.tap(.start) }
                case .walking:
                    dragy
                    big("Mark a cone", "cone") { walk.tap(.cone) }
                    big("I'm at the finish", "flag.checkered") { walk.tap(.finish) }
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
                    Section {
                        ForEach(Array(p.marks.enumerated()), id: \.element.id) { i, m in
                            HStack {
                                Text("\(i + 1)").font(.callout.bold().monospacedDigit()).foregroundStyle(.orange).frame(width: 24)
                                TextField("Note", text: Binding(get: { m.note }, set: { walk.stage == .off ? session.setNote(m, $0) : walk.note(i, $0) }))
                            }
                            .swipeActions { if walk.stage != .off { Button("Delete", role: .destructive) { walk.removeMark(i) } } }
                        }
                    } header: { SectionTitle("Cones").textCase(nil) } footer: {
                        Text("Tap a note and use the keyboard's microphone to say it.")
                    }
                }
            }
        }
        .navigationTitle("Course walk")
    }

    private var help: String {
        if walk.holding != nil { return "Hold the Dragy still until the phone buzzes." }
        switch walk.stage {
        case .off: return "Take the Dragy along. You can lock the phone between taps."
        case .atStart: return "Stand between the start lights with the Dragy, then tap."
        case .walking: return "Hold the Dragy over a cone that decides your line, then tap. At the finish, stand between the lights."
        }
    }

    private func big(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if walk.holding != nil { Label("Hold still…", systemImage: "hand.raised") } else if icon == "cone" { Text(title) } else { Label(title, systemImage: icon) }
            }
            .font(.title2.bold()).frame(maxWidth: .infinity).padding(.vertical, 16)
        }
        .foregroundStyle(Theme.cyan)
        .disabled(walk.holding != nil)
    }

    private var dragy: some View {
        ValueRow("Dragy", gps.state == .off ? "Bluetooth off" : gps.state != .ready ? "searching, is it on?"
                 : gps.shown.map { $0.good ? "within \(WalkMap.feet($0.hAcc))" : "\($0.sats) satellites, waiting" } ?? "no position yet")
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
            for (i, c) in cones.enumerated() {
                let q = at(c)
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18)), with: .color(.orange))
                ctx.draw(Text("\(i + 1)").font(.caption2.bold()).foregroundStyle(.black), at: q)
            }
            for (name, q) in [("Start", at(line[0])), ("Finish", at(line[line.count - 1]))] {
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)), with: .color(.white))
                ctx.draw(Text(name).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: q.x, y: q.y + 13))
            }
        }
        .accessibilityLabel("Map of the walked course, \(Self.feet(path.length)), \(path.marks.count) cones")
    }
}
