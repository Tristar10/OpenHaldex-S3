import Foundation

/// One moment of a run, as the overlay shows it. nil: the car didn't send it.
struct OverlayFrame: Equatable {
    enum Phase { case before, running, finished }
    var phase = Phase.before
    /// Seconds since the start line, standing still at the finish time afterwards.
    var time = 0.0
    var mph = 0.0
    /// The car's acceleration in g: to the right and forward.
    var g = OverlayPoint(0, 0)
    var trail: [OverlayPoint] = []
    /// On the map, see OverlayData.path.
    var spot = 0.0
    var rpm: Double?, gear: Int?, gas: Double?, brake: Double?, steer: Double?
    var abs: Bool?, esp: Bool?, lock: Double?
    /// Seconds behind (positive) or ahead of the other run at the same place.
    var delta: Double?
    /// Metres to the left of the ideal line, and its speed there.
    var line: Double?, idealMph: Double?
}

struct OverlayPoint: Equatable {
    var x: Double, y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// Behind or ahead of another run, by time into this one (coach-bridge.js).
struct RunDelta: Codable, Equatable { var run: String, t: [Double], d: [Double] }

/// A run resampled for drawing, with everything slow done once.
struct OverlayData {
    let time: Double
    let delta: RunDelta?
    /// "Run 2", what the delta is against.
    let rival: String
    /// Metres, north up. A point for each sample.
    let path: [OverlayPoint]
    /// The ideal line on the same map. Empty without one.
    let ideal: [OverlayPoint]
    private let line: IdealLine.Follow?, idealV: [Double]
    /// Seconds into the run of the first sample.
    private let from: Double
    private let v: [Double], ax: [Double], ay: [Double]
    private let car: [CarChannel: [Double]]
    private let brakeMax: Double
    private static let hz = 20.0

    init(_ run: SavedRun, delta: RunDelta? = nil, rival: String = "", ideal: IdealLine? = nil) {
        let t = run.fixes.map(\.time), first = t.first ?? 0, n = max(2, Int(((t.last ?? 0) - first) * Self.hz) + 1)
        let grid = (0..<n).map { first + Double($0) / Self.hz }, m = run.motion(grid)
        func calm(_ a: [Double]) -> [Double] {
            a.indices.map { i in let w = a[max(0, i - 3)...min(a.count - 1, i + 3)]; return w.reduce(0, +) / Double(w.count) }
        }
        time = run.time
        self.delta = delta
        self.rival = rival
        from = first - run.start
        v = m.v
        ax = calm(m.ax)
        ay = calm(m.ay)
        let g = Gate(lat: run.fixes.first?.lat ?? 0, lon: run.fixes.first?.lon ?? 0, heading: 0)
        let p = run.fixes.map { g.position($0) }
        line = ideal?.follow(run)
        idealV = ideal?.v ?? []
        var mapped: [OverlayPoint] = []
        if line != nil, let l = ideal {
            let to = g.position(GPSFix(time: 0, lat: l.lat, lon: l.lon, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
            for i in l.x.indices { mapped.append(OverlayPoint(l.x[i] + to.across, l.y[i] + to.along)) }
        }
        self.ideal = mapped
        path = zip(SavedRun.interp(grid, t, p.map(\.across)), SavedRun.interp(grid, t, p.map(\.along))).map { OverlayPoint($0, $1) }
        var c: [CarChannel: [Double]] = [:]
        for ch in [CarChannel.rpm, .gear, .throttle, .brake, .steer, .abs, .esp, .lock] {
            guard let s = run.car[ch.rawValue], run.covers(s.t) else { continue }
            // Lights and gears switch, they don't slide.
            c[ch] = [.gear, .abs, .esp].contains(ch) ? Self.latest(grid, s.t, s.v) : SavedRun.interp(grid, s.t, s.v)
        }
        // Which way is positive depends on the car, so the corners decide. Clockwise is right.
        if let s = c[.steer], zip(s, m.ay).reduce(0, { $0 + $1.0 * $1.1 }) > 0 { c[.steer] = s.map { -$0 } }
        car = c
        brakeMax = max(30, c[.brake]?.max() ?? 0)
    }

    private static func latest(_ q: [Double], _ x: [Double], _ y: [Double]) -> [Double] {
        var j = 0
        return q.map { t in while j < x.count - 1, x[j + 1] <= t { j += 1 }; return y[j] }
    }

    /// `t`: seconds since the start line.
    func frame(at t: Double) -> OverlayFrame {
        let i = min(Double(v.count - 1), max(0, (t - from) * Self.hz)), k = min(v.count - 2, Int(i)), u = i - Double(k)
        func at(_ a: [Double]) -> Double { a[k] + (a[k + 1] - a[k]) * u }
        func now(_ c: CarChannel) -> Double? { car[c].map { $0[k] } }
        var f = OverlayFrame()
        f.phase = t < 0 ? .before : t < time ? .running : .finished
        f.time = min(time, max(0, t))
        f.mph = at(v) * 2.23694
        // Left-hand corners are positive in the data.
        f.g = OverlayPoint(-at(ay), at(ax))
        f.trail = stride(from: max(0, k - 16), through: k, by: 2).map { OverlayPoint(-ay[$0], ax[$0]) } + [f.g]
        f.spot = i
        f.rpm = car[.rpm].map(at)
        f.gear = now(.gear).map { Int($0) }
        f.gas = car[.throttle].map { min(1, max(0, at($0) / 100)) }
        f.brake = car[.brake].map { min(1, max(0, at($0) / brakeMax)) }
        f.steer = car[.steer].map(at)
        f.abs = now(.abs).map { $0 > 0.5 }
        f.esp = now(.esp).map { $0 > 0.5 }
        f.lock = car[.lock].map { min(1, max(0, at($0) / 100)) }
        if let l = line, f.phase == .running {
            f.line = SavedRun.interp([f.time], l.t, l.left)[0]
            f.idealMph = SavedRun.interp([f.time], l.t, idealV)[0] * 2.23694
        }
        if let d = delta, t >= 0, !d.t.isEmpty { f.delta = SavedRun.interp([f.time], d.t, d.d)[0] }
        return f
    }
}

struct OverlayInk: Equatable {
    var r: Double, g: Double, b: Double, a = 1.0
    func fade(_ x: Double) -> OverlayInk { OverlayInk(r: r, g: g, b: b, a: a * x) }
    func to(_ o: OverlayInk, _ u: Double) -> OverlayInk { OverlayInk(r: r + (o.r - r) * u, g: g + (o.g - g) * u, b: b + (o.b - b) * u, a: a + (o.a - a) * u) }

    // The app's Theme.
    static let navy = OverlayInk(r: 0.020, g: 0.035, b: 0.110), blue = OverlayInk(r: 0.150, g: 0.300, b: 1.000)
    static let cyan = OverlayInk(r: 0.400, g: 0.860, b: 1.000), pink = OverlayInk(r: 1.000, g: 0.330, b: 0.560)
    static let ice = OverlayInk(r: 0.880, g: 0.930, b: 1.000), white = OverlayInk(r: 1, g: 1, b: 1)
    static let amber = OverlayInk(r: 1.000, g: 0.720, b: 0.100), green = OverlayInk(r: 0.250, g: 0.950, b: 0.550)
}

/// What to draw, without saying how: the app draws it with Core Graphics, the tests as SVG.
enum OverlayShape: Equatable {
    enum Anchor { case left, middle, right }
    case line([OverlayPoint], OverlayInk, width: Double)
    case area([OverlayPoint], OverlayInk)
    case box(x: Double, y: Double, w: Double, h: Double, r: Double, fill: OverlayInk?, edge: OverlayInk?, width: Double)
    case disc(OverlayPoint, r: Double, OverlayInk)
    /// y is the baseline.
    case text(String, x: Double, y: Double, size: Double, Anchor, OverlayInk)
}

/// Where everything goes. Sizes are in pixels of a 1080p video.
enum Overlay {
    enum Format: String, CaseIterable {
        /// 1920 x 1080.
        case wide
        /// The same for a small player on the phone: fewer pixels, larger gauges.
        case small
        /// 1080 x 1920 for Reels, Shorts and TikTok: video on top, gauges below it, clear
        /// of the caption and buttons those apps put over the lower end.
        case tall

        var size: (w: Double, h: Double) { self == .tall ? (1080, 1920) : (1920, 1080) }
        /// The part the video fills.
        var video: (w: Double, h: Double) { self == .tall ? (1080, 1010) : (1920, 1080) }
    }
    enum Part: String, CaseIterable, Codable { case time, dash, g, map, line }

    static let shiftRPM = 6300.0, topRPM = 7000.0

    static func shapes(_ d: OverlayData, _ f: OverlayFrame, _ format: Format, parts: Set<Part>) -> [OverlayShape] {
        var p = Pen()
        let k = format == .small ? 1.55 : format == .tall ? 1.32 : 1, edge = 48.0, low = 1080 - edge - 188 * k
        if format == .tall { backdrop(&p) }
        if parts.contains(.time) {
            p.move(edge, format == .tall ? 250 : edge, format == .tall ? 1.4 : k)
            clock(&p, d, f)
        }
        if parts.contains(.line), let left = f.line, let v = f.idealMph {
            let s = format == .tall ? 1.25 : k
            p.move((format == .tall ? 1080 : 1920) - edge - 300 * s, format == .tall ? 250 : edge, s)
            line(&p, left, v, f.mph)
        }
        if parts.contains(.dash) {
            p.move(edge, format == .tall ? 1056 : low, k)
            dash(&p, f)
        }
        // As wide as the gauges above it.
        let w = field(parts, map: format == .tall ? 500 : 240)
        if w > 0 {
            if format == .tall { p.move(edge, 1056 + 188 * k + 22, k) } else { p.move(1920 - edge - w * k, low, k) }
            self.field(&p, d, f, parts, w)
        }
        return p.shapes
    }

    // MARK: Parts, each in its own coordinates

    private static func panel(_ p: inout Pen, _ w: Double, _ h: Double) {
        p.box(0, 0, w, h, 26, fill: .navy.fade(0.66), edge: .cyan.fade(0.28), 2)
    }

    private static func clock(_ p: inout Pen, _ d: OverlayData, _ f: OverlayFrame) {
        let done = f.phase == .finished
        panel(&p, f.delta == nil ? 262 : 420, 104)
        p.text(String(format: done ? "%.3f" : "%.2f", f.time), 26, 80, 84, .left, done ? .cyan : .white)
        if let x = f.delta {
            p.text(String(format: "%+.2f", x), 398, 54, 46, .right, x > 0 ? .pink : .green)
            p.text("vs \(d.rival)", 398, 84, 24, .right, .ice.fade(0.75))
        }
    }

    /// The ideal line is the mark in the middle, the dot is the car: dot on the left, car too far left.
    private static func line(_ p: inout Pen, _ left: Double, _ ideal: Double, _ mph: Double) {
        panel(&p, 300, 104)
        let feet = left * 3.281, near = abs(feet) < 2, c: OverlayInk = near ? .green : abs(feet) < 5 ? .amber : .pink
        p.text("\(Int(ideal.rounded()))", 24, 54, 48, .left, .green)
        p.text("ideal", 78, 54, 24, .left, .ice.fade(0.75))
        p.text(near ? "on line" : "\(Int(abs(feet).rounded())) ft \(feet > 0 ? "left" : "right")", 278, 54, 34, .right, c)
        p.line([(28, 80), (272, 80)], .white.fade(0.2), 8)
        p.line([(150, 68), (150, 92)], .green, 6)
        p.disc(150 - max(-1, min(1, feet / 10)) * 118, 80, 11, c)
    }

    private static func dash(_ p: inout Pen, _ f: OverlayFrame) {
        let car = f.rpm != nil || f.gas != nil || f.brake != nil || f.steer != nil
        let w = car ? 684.0 : 300.0
        panel(&p, w, 188)
        // Leaning like the stripes on the car.
        if let rpm = f.rpm {
            let n = 32, x0 = 24.0, step = (w - 52) / Double(n)
            for i in 0..<n {
                let at = Double(i + 1) / Double(n) * topRPM, x = x0 + Double(i) * step
                let lit: OverlayInk = at > shiftRPM ? .pink : .blue.to(.cyan, min(1, at / 5200))
                p.area([(x + 6, 18), (x + 6 + step - 5, 18), (x + step - 5, 38), (x, 38)], rpm >= at - topRPM / Double(n) / 2 ? lit : .white.fade(0.13))
            }
        }
        if let g = f.gear, f.rpm != nil {
            p.text(g == 0 ? "N" : g == 8 ? "R" : "\(g)", 62, 158, 128, .middle, (f.rpm ?? 0) > shiftRPM ? .pink : .cyan)
        }
        let x = car ? 262.0 : 196.0, y = car ? 158.0 : 138
        p.text("\(Int(f.mph.rounded()))", x, y, 128, .right, .white)
        p.text("mph", x + 8, y, 28, .left, .ice.fade(0.75))
        guard car else { return }

        if let s = f.steer { wheel(&p, 396, 112, 50, s) }
        if let b = f.brake { bar(&p, 478, b, .pink, "BRK") }
        if let t = f.gas { bar(&p, 530, t, .cyan, "GAS") }
        light(&p, 584, 56, "ABS", f.abs, .amber)
        light(&p, 584, 98, "ESP", f.esp, .pink)
        if let l = f.lock {
            // How much the Haldex sends to the back.
            p.box(584, 140, 78, 34, 9, fill: .white.fade(0.08), edge: nil, 0)
            if l > 0.03 { p.box(584, 140, max(18, 78 * l), 34, 9, fill: .blue, edge: nil, 0) }
            p.text("AWD", 623, 165, 24, .middle, l > 0.03 ? .white : .ice.fade(0.35))
        }
    }

    private static func bar(_ p: inout Pen, _ x: Double, _ v: Double, _ c: OverlayInk, _ name: String) {
        let top = 54.0, h = 92.0
        p.box(x, top, 34, h, 8, fill: .white.fade(0.12), edge: nil, 0)
        if v > 0.02 { p.box(x, top + h * (1 - v), 34, h * v, min(8, h * v / 2), fill: c, edge: nil, 0) }
        p.text(name, x + 17, 172, 24, .middle, .ice.fade(0.75))
    }

    private static func light(_ p: inout Pen, _ x: Double, _ y: Double, _ name: String, _ on: Bool?, _ c: OverlayInk) {
        guard let on else { return }
        if on { p.box(x - 5, y - 5, 88, 44, 13, fill: c.fade(0.35), edge: nil, 0) }
        p.box(x, y, 78, 34, 9, fill: on ? c : .white.fade(0.08), edge: nil, 0)
        p.text(name, x + 39, y + 25, 24, .middle, on ? .navy : .ice.fade(0.35))
    }

    private static func wheel(_ p: inout Pen, _ x: Double, _ y: Double, _ r: Double, _ degrees: Double) {
        func at(_ a: Double, _ q: Double) -> (Double, Double) {
            let t = (a + degrees) * .pi / 180
            return (x + sin(t) * q, y - cos(t) * q)
        }
        p.line(stride(from: 0.0, through: 360, by: 10).map { at($0, r) }, .ice.fade(0.9), 9)
        for a in [90.0, 180, 270] { p.line([at(a, 12), at(a, r)], .ice.fade(0.9), 8) }
        p.disc(x, y, 13, .ice.fade(0.9))
        // The mark at the top of the wheel tells left from right at a glance.
        p.line(stride(from: -16.0, through: 16, by: 4).map { at($0, r) }, .pink, 11)
    }

    private static func field(_ parts: Set<Part>, map: Double) -> Double {
        (parts.contains(.g) ? 164 : 0) + (parts.contains(.map) ? map : 0) + (parts.contains(.g) || parts.contains(.map) ? 20 : 0)
    }

    private static func field(_ p: inout Pen, _ d: OverlayData, _ f: OverlayFrame, _ parts: Set<Part>, _ w: Double) {
        panel(&p, w, 188)
        var x = 10.0
        if parts.contains(.g) {
            let cx = x + 82, cy = 82.0, r = 62.0, full = 1.3
            func spot(_ q: OverlayPoint) -> (Double, Double) {
                let l = max(1, hypot(q.x, q.y) / full)
                return (cx + q.x / full / l * r, cy - q.y / full / l * r)
            }
            p.disc(cx, cy, r, .white.fade(0.08))
            for q in [0.5, 1.0] {
                let l = r * q / full
                let ring = stride(from: 0.0, through: 360, by: 12).map { (a: Double) -> (Double, Double) in
                    let t = a * .pi / 180
                    return (cx + sin(t) * l, cy - cos(t) * l)
                }
                p.line(ring, .ice.fade(0.35), 1.5)
            }
            for i in f.trail.indices.dropFirst() {
                p.line([spot(f.trail[i - 1]), spot(f.trail[i])], .cyan.fade(0.75 * Double(i) / Double(f.trail.count)), 5)
            }
            let q = spot(f.g)
            p.disc(q.0, q.1, 10, .pink)
            p.text(String(format: "%.1f g", hypot(f.g.x, f.g.y)), cx, 174, 26, .middle, .ice.fade(0.9))
            x += 164
        }
        if parts.contains(.map) { map(&p, d, f, parts, x + 12, 20, w - 34 - (x - 10), 148) }
    }

    private static func map(_ p: inout Pen, _ d: OverlayData, _ f: OverlayFrame, _ parts: Set<Part>, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        // A long course lies down if that makes it larger.
        let px = d.path.map(\.x), py = d.path.map(\.y)
        guard let x0 = px.min(), let x1 = px.max(), let y0 = py.min(), let y1 = py.max(), d.path.count > 2 else { return }
        let a = max(x1 - x0, 1), b = max(y1 - y0, 1), turn = min(w / b, h / a) > min(w / a, h / b)
        let k = turn ? min(w / b, h / a) : min(w / a, h / b)
        func at(_ q: OverlayPoint) -> (Double, Double) {
            let u = q.x - (x0 + x1) / 2, v = q.y - (y0 + y1) / 2
            return turn ? (x + w / 2 + v * k, y + h / 2 + u * k) : (x + w / 2 + u * k, y + h / 2 - v * k)
        }
        let step = max(1, d.path.count / 220), now = Int(f.spot)
        let all = Array(stride(from: 0, to: d.path.count, by: step)) + [d.path.count - 1]
        p.line(all.map { at(d.path[$0]) }, .ice.fade(0.35), 5)
        if parts.contains(.line), d.ideal.count > 1 { p.line(stride(from: 0, to: d.ideal.count, by: 2).map { at(d.ideal[$0]) }, .green.fade(0.8), 2) }
        let done = all.filter { $0 < now } + [now]
        if done.count > 1 { p.line(done.map { at(d.path[$0]) }, .cyan, 5) }
        let q = at(d.path[now])
        p.disc(q.0, q.1, 13, .navy)
        p.disc(q.0, q.1, 9, .pink)
    }

    /// Behind the gauges of the tall format.
    private static func backdrop(_ p: inout Pen) {
        p.move(0, 0, 1)
        p.box(0, 1010, 1080, 910, 0, fill: .navy, edge: nil, 0)
        for (x, w, c) in [(-40.0, 520.0, OverlayInk.blue), (496, 300, .cyan), (812, 120, .pink), (948, 180, .white)] {
            p.area([(x + 12, 1004), (x + 12 + w, 1004), (x + w, 1022), (x, 1022)], c)
        }
    }

    /// Collects shapes, moved and scaled.
    private struct Pen {
        private(set) var shapes: [OverlayShape] = []
        private var dx = 0.0, dy = 0.0, k = 1.0
        mutating func move(_ x: Double, _ y: Double, _ scale: Double) { dx = x; dy = y; k = scale }
        private func at(_ q: (Double, Double)) -> OverlayPoint { OverlayPoint(dx + q.0 * k, dy + q.1 * k) }

        mutating func line(_ q: [(Double, Double)], _ c: OverlayInk, _ w: Double) { shapes.append(.line(q.map(at), c, width: w * k)) }
        mutating func area(_ q: [(Double, Double)], _ c: OverlayInk) { shapes.append(.area(q.map(at), c)) }
        mutating func disc(_ x: Double, _ y: Double, _ r: Double, _ c: OverlayInk) { shapes.append(.disc(at((x, y)), r: r * k, c)) }
        mutating func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, fill: OverlayInk?, edge: OverlayInk?, _ width: Double) {
            let q = at((x, y))
            shapes.append(.box(x: q.x, y: q.y, w: w * k, h: h * k, r: r * k, fill: fill, edge: edge, width: width * k))
        }
        mutating func text(_ s: String, _ x: Double, _ y: Double, _ size: Double, _ a: OverlayShape.Anchor, _ c: OverlayInk) {
            let q = at((x, y))
            shapes.append(.text(s, x: q.x, y: q.y, size: size * k, a, c))
        }
    }
}
