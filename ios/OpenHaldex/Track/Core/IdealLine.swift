import Foundation

/// What the car has shown it can do on this course, in m/s².
struct GripUsed: Equatable {
    var lateral: Double, brake: Double, drive: Double
    /// How fast the sideways force changes from one side to the other, in m/s³.
    var turnIn: Double
}

/// The quickest line past the recorded cones for the grip the driver already uses.
///
/// A point car with one friction ellipse, on a path that may move sideways from the best run.
/// The grip is scaled until the model drives the best run's own line in the best run's own time, so
/// what it gains comes from the line. It knows the recorded cones and nothing about other gates,
/// so the line stays close to where the car has been.
struct IdealLine: Equatable {
    static let step = 2.0
    /// Metres the line may leave the strip already driven: with recorded cones, and without any.
    static let beyond = 1.0, beyondWithoutCones = 0.3
    /// The same next to a cone or wall, where the edge is known.
    static let beyondAtCone = 3.0
    /// Metres between the side of the car and a cone.
    static let coneRoom = 0.3

    let lat: Double, lon: Double
    /// Metres east and north of lat, lon, every two metres along the best run.
    let x: [Double], y: [Double]
    /// Model speed in m/s and seconds from the start line.
    let v: [Double], t: [Double]
    let grip: GripUsed
    /// The best run's time: what the model needs for that run's own line.
    let from: Double
    var time: Double { t.last ?? 0 }
    var gain: Double { from - time }

    // The best run's line, with unit vectors to the left.
    private let refX: [Double], refY: [Double], leftX: [Double], leftY: [Double]
    private let offset: [Double]

    // MARK: Finding it

    init?(runs: [SavedRun], walk: WalkedPath?) {
        let counted = runs.filter { !$0.skip }
        guard let best = counted.min(by: { $0.time < $1.time }), let origin = best.fixes.first else { return nil }
        let zero = Gate(lat: origin.lat, lon: origin.lon, heading: 0)
        guard let ref = Trace(best, zero), ref.x.count > 30 else { return nil }
        let others = counted.filter { $0.id != best.id }.compactMap { Trace($0, zero) }
        let n = ref.x.count, (lx, ly) = Self.left(ref.x, ref.y)

        var lo = [Double](repeating: 0, count: n), hi = lo
        for o in others {
            guard let q = Self.offsets(of: o, x: ref.x, y: ref.y, leftX: lx, leftY: ly) else { continue }
            for i in 0..<n { lo[i] = min(lo[i], q[i]); hi[i] = max(hi[i], q[i]) }
        }
        let driven = (lo, hi), marks = walk?.marks ?? [], walls = walk?.walls ?? [], room = marks.isEmpty && walls.isEmpty ? Self.beyondWithoutCones : Self.beyond
        for i in 0..<n { lo[i] -= room; hi[i] += room }
        /// The nearest point of the reference and how far to its left something stands.
        func place(_ lat: Double, _ lon: Double) -> (i: Int, left: Double)? {
            let p = zero.position(GPSFix(time: 0, lat: lat, lon: lon, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
            var near = 0, far = Double.infinity
            for i in 0..<n { let d = hypot(ref.x[i] - p.across, ref.y[i] - p.along); if d < far { far = d; near = i } }
            return far < 15 ? (near, (p.across - ref.x[near]) * lx[near] + (p.along - ref.y[near]) * ly[near]) : nil
        }
        /// Keeps the car clear of it. Never farther out than a run already was: then the GPS is off, not the driver.
        func keep(_ side: ConeSide, of left: Double, by gap: Double, at r: ClosedRange<Int>) {
            for k in r where k >= 0 && k < n {
                if side == .right { lo[k] = max(driven.0[k] - Self.beyondAtCone, min(driven.0[k], left + gap)) }
                else { hi[k] = min(driven.1[k] + Self.beyondAtCone, max(driven.1[k], left - gap)) }
            }
        }
        for (m, pass) in zip(marks, walk.map { SavedRun.conePasses($0, run: best, runs: counted) } ?? []) {
            guard let side = pass.side, let c = place(m.lat, m.lon) else { continue }
            keep(side, of: c.left, by: SavedRun.halfCar + max(Self.coneRoom, m.hAcc ?? 0), at: (c.i - 2)...(c.i + 2))
        }
        for (w, pass) in zip(walls, walk.map { SavedRun.wallPasses($0, run: best, runs: counted) } ?? []) {
            guard let side = pass.side else { continue }
            // Every point of the reference beside the wall, with the spot of the wall next to it.
            var beside: [Int: Double] = [:], last: (i: Int, left: Double)?
            for (a, b) in zip(w.lat, w.lon) {
                guard let c = place(a, b) else { last = nil; continue }
                if let l = last, abs(c.i - l.i) < 10 {
                    for k in min(l.i, c.i)...max(l.i, c.i) {
                        let u = c.i == l.i ? 1 : Double(k - l.i) / Double(c.i - l.i), d = l.left + (c.left - l.left) * u
                        beside[k] = beside[k].map { side == .right ? max($0, d) : min($0, d) } ?? d
                    }
                }
                last = c
            }
            for (k, d) in beside { keep(side, of: d, by: SavedRun.halfCar + max(Self.coneRoom, walk?.accuracy ?? 0), at: k...k) }
        }
        // Lined up at the start as in the best run.
        lo[0] = 0; hi[0] = 0

        guard var g = Self.grip([ref] + others) else { return nil }
        // Twice: which wiggles are GPS noise depends a little on the grip.
        let car = Car(count: n)
        var own = [Double](repeating: 0, count: n)
        for _ in 0..<2 {
            let ox = (0..<n).map { ref.x[$0] + own[$0] * lx[$0] }, oy = (0..<n).map { ref.y[$0] + own[$0] * ly[$0] }
            // More grip makes the model faster, so halving finds the grip that takes the best run's time.
            var a = 0.4, b = 2.5
            for _ in 0..<30 {
                let k = (a * b).squareRoot()
                if car.drive(ox, oy, g.scaled(k), start: ref.v[0]) > best.time { a = k } else { b = k }
            }
            guard a > 0.45, b < 2.2 else { return nil }
            g = g.scaled(b)
            own = Self.calm(ref.x, ref.y, lx, ly, g, start: ref.v[0])
        }
        let first = car.drive((0..<n).map { ref.x[$0] + own[$0] * lx[$0] }, (0..<n).map { ref.y[$0] + own[$0] * ly[$0] }, g, start: ref.v[0])
        for i in 0..<n { lo[i] = min(lo[i], own[i]); hi[i] = max(hi[i], own[i]) }
        let q = Self.search(ref.x, ref.y, lx, ly, from: own, lo, hi, g, start: ref.v[0], [(30, [0.8, 0.3]), (15, [0.5, 0.2]), (8, [0.3, 0.1]), (15, [0.1]), (5, [0.1, 0.04])])
        let px = (0..<n).map { ref.x[$0] + q[$0] * lx[$0] }, py = (0..<n).map { ref.y[$0] + q[$0] * ly[$0] }
        _ = car.drive(px, py, g, start: ref.v[0])
        lat = origin.lat; lon = origin.lon
        x = px; y = py; v = car.v; t = car.t
        grip = g; from = first
        refX = ref.x; refY = ref.y; leftX = lx; leftY = ly; offset = q
    }

    /// Metres of sideways wiggle that is taken as GPS noise. Without this the model would "gain"
    /// seconds just by driving the measured line without its noise.
    static let noise = 0.3

    /// The same line without the noise: the quickest one within that distance.
    private static func calm(_ x: [Double], _ y: [Double], _ lx: [Double], _ ly: [Double], _ g: GripUsed, start: Double) -> [Double] {
        let n = x.count
        return search(x, y, lx, ly, from: .init(repeating: 0, count: n), .init(repeating: -noise, count: n), .init(repeating: noise, count: n), g, start: start,
                      [(15, [0.2]), (8, [0.2, 0.1]), (5, [0.1, 0.04])])
    }

    /// Pushes a line sideways in ever smaller bumps and keeps what makes it quicker.
    private static func search(_ x: [Double], _ y: [Double], _ lx: [Double], _ ly: [Double], from: [Double], _ lo: [Double], _ hi: [Double],
                               _ g: GripUsed, start: Double, _ steps: [(width: Int, moves: [Double])]) -> [Double] {
        let n = x.count, car = Car(count: n)
        var q = from, px = (0..<n).map { x[$0] + from[$0] * lx[$0] }, py = (0..<n).map { y[$0] + from[$0] * ly[$0] }
        var now = car.drive(px, py, g, start: start)
        for (width, moves) in steps {
            for d in moves {
                for _ in 0..<12 {
                    let before = now
                    for c in stride(from: 0, through: n - 1, by: max(1, width / 3)) {
                        for s in [d, -d] {
                            let r = max(0, c - width)...min(n - 1, c + width), old = Array(q[r])
                            for i in r {
                                let u = Double(i - c) / Double(width), w = 1 - u * u
                                q[i] = min(hi[i], max(lo[i], q[i] + s * w * w))
                                px[i] = x[i] + q[i] * lx[i]; py[i] = y[i] + q[i] * ly[i]
                            }
                            let t = car.drive(px, py, g, start: start)
                            if t < now - 1e-6 { now = t } else {
                                for i in r { q[i] = old[i - r.lowerBound]; px[i] = x[i] + q[i] * lx[i]; py[i] = y[i] + q[i] * ly[i] }
                            }
                        }
                    }
                    if before - now < 0.0005 { break }
                }
            }
        }
        return q
    }

    // MARK: Comparing a run with it

    /// A run at each point of the ideal line.
    struct Follow: Equatable {
        /// Metres the car was to the left of the ideal line, its speed, and seconds into the run.
        var left: [Double], v: [Double], t: [Double]
        /// Where the car was, like the ideal line's own x and y.
        var x: [Double], y: [Double]
        /// Seconds the model needs up to here on the line the run took.
        var model: [Double]
    }

    func follow(_ run: SavedRun) -> Follow? {
        guard let r = Trace(run, Gate(lat: lat, lon: lon, heading: 0)),
              let q = Self.offsets(of: r, x: refX, y: refY, leftX: leftX, leftY: leftY, extra: [r.v, r.t]) else { return nil }
        let n = refX.count, off = Array(q[0..<n]), car = Car(count: n)
        let ox = (0..<n).map { refX[$0] + off[$0] * leftX[$0] }, oy = (0..<n).map { refY[$0] + off[$0] * leftY[$0] }
        let own = Self.calm(ox, oy, leftX, leftY, grip, start: v[0])
        _ = car.drive((0..<n).map { ox[$0] + own[$0] * leftX[$0] }, (0..<n).map { oy[$0] + own[$0] * leftY[$0] }, grip, start: v[0])
        return Follow(left: (0..<n).map { off[$0] - offset[$0] }, v: Array(q[n..<2 * n]), t: Array(q[(2 * n)...]), x: ox, y: oy, model: car.t)
    }

    struct Tip: Equatable, Identifiable {
        var corner: Int
        /// What the line costs by the model.
        var seconds: Double
        var title: String, detail: String
        /// The points of the line from the corner's start to its end.
        var range: ClosedRange<Int>
        var id: Int { corner }
    }

    /// The corners where another line gains the most, at most three.
    func tips(_ f: Follow, sections: [CoachReport.Section]) -> [Tip] {
        func index(_ s: Double) -> Int { f.t.firstIndex { $0 >= s } ?? f.t.count - 1 }
        return sections.compactMap { s -> Tip? in
            guard let at = s.at, let mid = s.mid, let end = s.end else { return nil }
            let a = index(at), m = index(mid), b = index(end)
            guard b > a else { return nil }
            let loss = (f.model[b] - f.model[a]) - (t[b] - t[a])
            let places = [("On the way in", a), ("At the slowest point", m), ("On the way out", b)]
            guard loss >= 0.05, let p = places.max(by: { abs(f.left[$0.1]) < abs(f.left[$1.1]) }), abs(f.left[p.1]) >= 0.6 else { return nil }
            func feet(_ d: Double) -> String { "\(Int((abs(d) * 3.281).rounded())) ft farther \(d > 0 ? "right" : "left")" }
            func mph(_ v: Double) -> Int { Int((v * 2.23694).rounded()) }
            let rest = places.filter { $0.1 != p.1 && abs(f.left[$0.1]) >= 0.6 }.map { "\($0.0.lowercased()) \(feet(f.left[$0.1]))" }
            return Tip(corner: s.n, seconds: loss, title: "\(p.0), \(feet(f.left[p.1]))",
                       detail: (rest.isEmpty ? "" : "Also " + rest.joined(separator: ", ") + ". ")
                           + "On the ideal line the slowest point is \(mph(v[a...b].min() ?? 0)) mph. You had \(mph(f.v[a...b].min() ?? 0)).", range: a...b)
        }.sorted { $0.seconds > $1.seconds }.prefix(3).map { $0 }
    }

    // MARK: Parts

    /// A run from line to line, a point every two metres, without GPS jitter.
    struct Trace {
        var x: [Double] = [], y: [Double] = [], v: [Double], t: [Double]

        init?(_ run: SavedRun, _ zero: Gate) {
            let f = run.fixes, t0 = f.map(\.time), p = f.map { zero.position($0) }
            guard f.count > 50, run.time > 10 else { return nil }
            for i in f.indices.dropFirst() where f[i].time > run.start && f[i - 1].time < run.finish && f[i].time - f[i - 1].time > 1 { return nil }
            // 50 a second and half a second beyond both ends, to smooth without shortening.
            let grid = stride(from: run.start - 0.5, through: run.finish + 0.5, by: 0.02).map { $0 }
            func calm(_ a: [Double]) -> [Double] {
                var out = SavedRun.interp(grid, t0, a)
                // Three passes of a moving mean are close to a bell curve, here about 0.15 s wide.
                for _ in 0..<3 {
                    var sum = [0.0]
                    for q in out { sum.append(sum.last! + q) }
                    out = out.indices.map { i in let k = min(6, i, out.count - 1 - i); return (sum[i + k + 1] - sum[i - k]) / Double(2 * k + 1) }
                }
                return out
            }
            let gx = calm(p.map(\.across)), gy = calm(p.map(\.along)), gv = calm(f.map(\.speed))
            var s = [0.0]
            for i in grid.indices.dropFirst() { s.append(s[i - 1] + hypot(gx[i] - gx[i - 1], gy[i] - gy[i - 1])) }
            let ends = SavedRun.interp([run.start, run.finish], grid, s), n = Int((ends[1] - ends[0]) / IdealLine.step)
            guard n > 30 else { return nil }
            let at = (0...n).map { ends[0] + (ends[1] - ends[0]) * Double($0) / Double(n) }
            x = SavedRun.interp(at, s, gx); y = SavedRun.interp(at, s, gy); v = SavedRun.interp(at, s, gv)
            t = SavedRun.interp(at, s, grid).map { $0 - run.start }
        }
    }

    private static func left(_ x: [Double], _ y: [Double]) -> ([Double], [Double]) {
        var a: [Double] = [], b: [Double] = []
        for i in x.indices {
            let p = max(0, i - 1), q = min(x.count - 1, i + 1), dx = x[q] - x[p], dy = y[q] - y[p], l = max(1e-9, hypot(dx, dy))
            a.append(-dy / l); b.append(dx / l)
        }
        return (a, b)
    }

    /// Metres to the left of the reference at each of its points, followed by the `extra` values there.
    /// nil if the run doesn't follow the same course.
    private static func offsets(of r: Trace, x: [Double], y: [Double], leftX: [Double], leftY: [Double], extra: [[Double]] = []) -> [Double]? {
        var out: [Double?] = [], more = extra.map { _ in [Double?]() }, j = 0
        for i in x.indices {
            func along(_ k: Int) -> Double { (r.x[k] - x[i]) * leftY[i] - (r.y[k] - y[i]) * leftX[i] }
            func across(_ k: Int) -> Double { (r.x[k] - x[i]) * leftX[i] + (r.y[k] - y[i]) * leftY[i] }
            var hit: Double?
            for k in j..<min(r.x.count - 1, j + 25) {
                let a = along(k), b = along(k + 1)
                guard a <= 0, b > 0 else { continue }
                let u = -a / (b - a), d = across(k) + u * (across(k + 1) - across(k))
                if abs(d) < 10 {
                    hit = d
                    for e in extra.indices { more[e].append(extra[e][k] + u * (extra[e][k + 1] - extra[e][k])) }
                    j = max(0, k - 2)
                    break
                }
            }
            out.append(hit)
            if hit == nil { for e in extra.indices { more[e].append(nil) }; j = min(j + 1, r.x.count - 2) }
        }
        guard out.filter({ $0 != nil }).count * 10 > out.count * 9 else { return nil }
        // The ends and single misses take their neighbour's value, in between a straight line.
        return ([out] + more).flatMap { a -> [Double] in
            let known = a.indices.filter { a[$0] != nil }
            return SavedRun.interp(a.indices.map(Double.init), known.map(Double.init), known.map { a[$0]! })
        }
    }

    /// From the hardest moments of all runs, leaving out the last few percent as noise.
    private static func grip(_ runs: [Trace]) -> GripUsed? {
        var side: [Double] = [], back: [Double] = [], push: [Double] = [], turn: [Double] = []
        for r in runs {
            let k = Car.bends(r.x, r.y), ay = k.indices.map { k[$0] * r.v[$0] * r.v[$0] }
            for i in 1..<(k.count - 2) {
                let ds = hypot(r.x[i + 1] - r.x[i], r.y[i + 1] - r.y[i]), ax = (r.v[i + 1] * r.v[i + 1] - r.v[i] * r.v[i]) / (2 * ds)
                side.append(abs(ay[i])); back.append(-ax); push.append(ax)
                turn.append(abs(ay[i + 1] - ay[i]) / ds * r.v[i])
            }
        }
        func top(_ a: [Double], _ q: Double) -> Double { a.sorted()[Int(Double(a.count - 1) * q)] }
        let g = GripUsed(lateral: top(side, 0.95), brake: top(back, 0.98), drive: top(push, 0.98), turnIn: top(turn, 0.95))
        return g.lateral > 2 && g.brake > 1 && g.drive > 0.5 && g.turnIn > 1 ? g : nil
    }

    /// Drives a path as fast as the grip allows. Keeps its arrays, because the search calls it thousands of times.
    final class Car {
        private(set) var v: [Double], t: [Double]
        private var k: [Double], ds: [Double]
        init(count n: Int) { v = .init(repeating: 0, count: n); t = v; k = v; ds = v }

        /// 1/radius at each point, positive to the left.
        static func bends(_ x: [Double], _ y: [Double]) -> [Double] {
            var k = [Double](repeating: 0, count: x.count)
            for i in 1..<(x.count - 1) { k[i] = bend(x, y, i) }
            return k
        }
        @inline(__always) private static func bend(_ x: [Double], _ y: [Double], _ i: Int) -> Double {
            let ax = x[i] - x[i - 1], ay = y[i] - y[i - 1], bx = x[i + 1] - x[i], by = y[i + 1] - y[i]
            let l = ((ax * ax + ay * ay) * (bx * bx + by * by) * ((ax + bx) * (ax + bx) + (ay + by) * (ay + by))).squareRoot()
            return l > 0 ? 2 * (ax * by - ay * bx) / l : 0
        }

        /// Seconds for the whole path. The start speed is given, the end is open.
        func drive(_ x: [Double], _ y: [Double], _ g: GripUsed, start: Double) -> Double {
            let n = x.count
            for i in 1..<(n - 1) { k[i] = Self.bend(x, y, i) }
            for i in 0..<(n - 1) { let a = x[i + 1] - x[i], b = y[i + 1] - y[i]; ds[i] = (a * a + b * b).squareRoot() }
            for i in 0..<n {
                let bend = abs(k[i])
                var top = bend > 1e-5 ? (g.lateral / bend).squareRoot() : 60
                if i > 0, i < n - 1 {
                    let change = abs(k[i + 1] - k[i - 1]) / (ds[i - 1] + ds[i])
                    if change > 1e-6 { top = min(top, cbrt(g.turnIn / change)) }
                }
                v[i] = min(60, top)
            }
            v[0] = min(v[0], max(start, 1))
            for i in 1..<n {
                let u = v[i - 1], used = abs(k[i - 1]) * u * u / g.lateral
                let a = g.drive * max(0, 1 - used * used).squareRoot()
                v[i] = min(v[i], (u * u + 2 * a * ds[i - 1]).squareRoot())
            }
            for i in (0..<(n - 1)).reversed() {
                let u = v[i + 1], used = abs(k[i + 1]) * u * u / g.lateral
                let a = g.brake * max(0, 1 - used * used).squareRoot()
                v[i] = min(v[i], (u * u + 2 * a * ds[i]).squareRoot())
            }
            t[0] = 0
            for i in 1..<n { t[i] = t[i - 1] + 2 * ds[i - 1] / (v[i - 1] + v[i]) }
            return t[n - 1]
        }
    }
}

extension GripUsed {
    func scaled(_ k: Double) -> GripUsed { GripUsed(lateral: lateral * k, brake: brake * k, drive: drive * k, turnIn: turnIn * k) }
}
