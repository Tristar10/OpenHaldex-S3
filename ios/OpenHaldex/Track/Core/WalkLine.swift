import Foundation

/// The line of a course out of the way someone walked it. Going to a cone or a wall and back, or
/// back from the end of a wall to a cone beside it, isn't part of the course. Both show as a turn on the spot,
/// which a car can't make.
enum WalkLine {
    /// Longest way cut out at one place, in metres: two hairpins in a row are longer.
    static let longestDetour = 50

    /// `x`, `y`: metres, a point about every metre. Returns the points to keep, and at which of
    /// them something was cut out before.
    static func keep(_ x: [Double], _ y: [Double]) -> (points: [Int], cuts: [Int]) {
        var on = Array(x.indices), cuts: Set<Int> = []
        func turn(_ a: Double, _ b: Double) -> Double { abs((a - b).remainder(dividingBy: 2 * .pi)) * 180 / .pi }
        func way(_ i: Int, _ j: Int) -> Double { atan2(y[on[j]] - y[on[i]], x[on[j]] - x[on[i]]) }
        func far(_ i: Int, _ j: Int) -> Double { hypot(x[on[j]] - x[on[i]], y[on[j]] - y[on[i]]) }

        var k = 1
        while k < on.count - 1 {
            guard turn(way(max(0, k - 3), k), way(k, min(on.count - 1, k + 3))) > 110 else { k += 1; continue }
            var best: (cost: Double, a: Int, b: Int)?
            let n = on.count - 1
            for a in max(0, k - longestDetour)...k {
                for b in k...min(n, a + longestDetour) where b > a + 1 {
                    // The first and last point are taps and stay. There is no way in or out to compare with.
                    let gap = far(a, b), into = a >= 2 ? way(max(0, a - 4), a) : nil, out = n - b >= 2 ? way(b, min(n, b + 4)) : nil
                    let bend = into.flatMap { i in out.map { turn(i, $0) } } ?? 0
                    guard bend < 120, gap < Double(b - a) * 0.8 else { continue }
                    if gap > 1.5 {
                        let c = way(a, b)
                        if let i = into, turn(i, c) > 60 { continue }
                        if let o = out, turn(o, c) > 60 { continue }
                    }
                    let cost = Double(b - a) + 0.4 * bend
                    if cost < best?.cost ?? .infinity { best = (cost, a, b) }
                }
            }
            guard let cut = best else { k += 1; continue }
            on.removeSubrange((cut.a + 1)..<cut.b)
            cuts.insert(on[cut.a + 1])
            k = max(1, cut.a - 3)
        }
        return (on, on.indices.filter { cuts.contains(on[$0]) })
    }

    /// Rounds off the corners the cuts left, over 5 m to each side.
    static func rounded(_ v: [Double], cuts: [Int]) -> [Double] {
        var out = v
        for i in Set(cuts.flatMap { ($0 - 6)...($0 + 5) }) where i > 0 && i < v.count - 1 {
            let r = min(5, i, v.count - 1 - i)
            out[i] = v[(i - r)...(i + r)].reduce(0, +) / Double(2 * r + 1)
        }
        return out
    }
}
