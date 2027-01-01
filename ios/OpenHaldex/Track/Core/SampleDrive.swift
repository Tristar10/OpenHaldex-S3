import Foundation

/// A made-up autocross run for the example on the Track page and for the tests:
/// a fixed 700 m path driven at the limit of the grip given.
enum SampleDrive {
    /// Three runs that lose time in different places.
    static let exampleSlow: [[(ClosedRange<Double>, Double)]] = [
        [(150...300, 0.72), (420...520, 0.8)], [(300...420, 0.75)], [(150...260, 0.85), (520...640, 0.7)],
    ]

    /// `slow`: stretches of the course (metres) driven with less grip, to make one run worse than another.
    static func fixes(from t0: Double, top: Double = 24, sideways: Double = 0,
                      slow: [(ClosedRange<Double>, Double)] = []) -> [GPSFix] {
        let length = 700, stopIn = 60
        func heading(_ s: Double) -> Double {
            guard s > 40, s < Double(length) - 40 else { return 0 }
            return 75 * sin((s - 40) / 50) * sin((s - 40) / 197.5)
        }
        var v = (0...(length + stopIn)).map { m -> Double in
            let s = Double(m), bend = abs(heading(s + 0.5) - heading(s - 0.5)) * .pi / 180
            let grip = slow.first { $0.0.contains(s) }?.1 ?? 1
            return min(top, (10 * grip / max(bend, 1e-4)).squareRoot())
        }
        v[0] = 0.3; v[v.count - 1] = 0.3
        for i in 1..<v.count { v[i] = min(v[i], (v[i - 1] * v[i - 1] + 2 * 4.5).squareRoot()) }
        for i in (0..<(v.count - 1)).reversed() { v[i] = min(v[i], (v[i + 1] * v[i + 1] + 2 * 8).squareRoot()) }

        let dt = 0.04, r = 6371000 * Double.pi / 180, lat0 = 29.7, lon0 = -95.4
        var out: [GPSFix] = [], s = 0.0, x = sideways, y = 0.0, t = t0
        func add(_ speed: Double) {
            out.append(GPSFix(time: t, lat: lat0 + y / r, lon: lon0 + x / (r * cos(lat0 * .pi / 180)), speed: speed,
                              heading: (heading(s) + 360).truncatingRemainder(dividingBy: 360), hAcc: 0.2, sats: 20, good: true))
            t += dt
        }
        for _ in 0..<75 { add(0) }
        while s < Double(v.count - 1) {
            let i = Int(s), now = v[i] + (v[i + 1] - v[i]) * (s - Double(i)), h = heading(s) * .pi / 180
            add(now)
            s += now * dt; x += now * sin(h) * dt; y += now * cos(h) * dt
        }
        for _ in 0..<100 { add(0) }
        return out
    }
}
