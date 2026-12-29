import Foundation

/// The one thing to do at a spot. Each has its own tone, color and symbol.
enum CueAction: String, Codable, CaseIterable { case brake, wait, release, gas }

struct Cue: Codable, Equatable, Identifiable {
    var corner: Int
    var action: CueAction
    /// Metres along the plan's line.
    var at: Double
    /// Wait until here.
    var until: Double?
    /// Seconds lost there to the best go.
    var loss: Double
    var why: String
    var id: String { "\(corner)\(action.rawValue)" }
}

/// What the coach wants said on the next run (coach-bridge.js), and the line to find the car on.
struct CuePlan: Codable, Equatable {
    /// x, y: metres east and north of lat, lon, a point every metre.
    var lat: Double, lon: Double, x: [Double], y: [Double]
    /// When the last run got to each point, and its speed there.
    var t: [Double], v: [Double]
    var cues: [Cue]
}

/// Follows the car along the course during a run and says when a cue is due.
struct CueTracker {
    struct Due: Equatable {
        var cue: Cue
        /// How long to show it.
        var seconds: Double
        /// How far ahead the spot is, in seconds.
        var ahead: Double
    }
    let plan: CuePlan
    /// Seconds before the spot, including the time the position and the sound need to arrive.
    let lead: Double
    private(set) var s = 0.0
    private(set) var lost = false
    private var open: [Cue]
    private var last: GPSFix?

    init(plan: CuePlan, cues: [Cue], lead: Double) {
        self.plan = plan
        self.lead = lead
        open = plan.x.count > 2 && plan.t.count == plan.x.count && plan.v.count == plan.x.count ? cues.sorted { $0.at < $1.at } : []
    }

    /// Call with every fix from the start line on.
    mutating func push(_ f: GPSFix) -> Due? {
        guard f.good, !open.isEmpty else { return nil }
        let p = Gate(lat: plan.lat, lon: plan.lon, heading: 0).position(f)
        // As in coach.js: only just ahead, so a course that crosses itself cannot jump.
        let reach = max(15, (last.map { f.time - $0.time } ?? 0) * 45)
        last = f
        var best = Double.infinity, at = s
        var j = max(0, Int(s) - 3)
        while j < plan.x.count - 1, Double(j) < s + reach {
            let dx = plan.x[j + 1] - plan.x[j], dy = plan.y[j + 1] - plan.y[j], l2 = max(dx * dx + dy * dy, 1e-9)
            let u = max(0, min(1, ((p.across - plan.x[j]) * dx + (p.along - plan.y[j]) * dy) / l2))
            let d = hypot(p.across - plan.x[j] - u * dx, p.along - plan.y[j] - u * dy)
            if d < best { best = d; at = Double(j) + u }
            j += 1
        }
        // Off course or spun: a cue at the wrong place is worse than none.
        lost = best > 12
        guard !lost else { return nil }
        s = max(s, at)
        while let c = open.first {
            guard c.at > s else { open.removeFirst(); continue }
            // The last run's time to the spot, faster or slower with today's speed.
            let ahead = (time(c.at) - time(s)) * min(1.5, max(0.7, plan.v[min(Int(s), plan.v.count - 1)] / max(f.speed, 1)))
            guard ahead <= lead else { return nil }
            open.removeFirst()
            // Too late to be of use, after a GPS hole for example.
            guard ahead > 0.4 else { continue }
            return Due(cue: c, seconds: c.until.map { max(1, ahead + time($0) - time(c.at)) } ?? 1.2, ahead: ahead)
        }
        return nil
    }

    private func time(_ at: Double) -> Double {
        let i = max(0, min(plan.t.count - 2, Int(at)))
        return plan.t[i] + (plan.t[i + 1] - plan.t[i]) * min(1, max(0, at - Double(i)))
    }
}

/// The tones, told apart by their rhythm and not only by pitch: a helmet and an engine
/// swallow a lot.
enum CueTone {
    static let rate = 44100.0

    /// (from Hz, to Hz, seconds); 0 Hz is a pause.
    static func parts(_ a: CueAction) -> [(Double, Double, Double)] {
        switch a {
        case .brake: return [(1500, 1500, 0.09), (0, 0, 0.06), (1500, 1500, 0.09), (0, 0, 0.06), (1500, 1500, 0.09)]
        case .wait: return [(700, 700, 0.55)]
        case .release: return [(1000, 1000, 0.13), (0, 0, 0.05), (1400, 1400, 0.2)]
        case .gas: return [(600, 2000, 0.4)]
        }
    }

    static func samples(_ a: CueAction) -> [Int16] {
        var out: [Int16] = [], phase = 0.0
        for (from, to, seconds) in parts(a) {
            let n = Int(seconds * rate)
            for i in 0..<n {
                phase += 2 * .pi * (from + (to - from) * Double(i) / Double(n)) / rate
                // Without a short fade each beep starts and ends with a click.
                let fade = min(1, Double(min(i, n - 1 - i)) / (0.008 * rate))
                // A little of the third harmonic carries over engine noise. The sum peaks at 0.71.
                out.append(from == 0 ? 0 : Int16(42000 * fade * (0.8 * sin(phase) + 0.2 * sin(3 * phase))))
            }
        }
        return out
    }

    static func wav(_ a: CueAction) -> Data {
        let pcm = samples(a)
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + pcm.count * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate) * 2); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); put(UInt32(pcm.count * 2))
        for v in pcm { put(v) }
        return d
    }
}
