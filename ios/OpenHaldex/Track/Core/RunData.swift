import Foundation

/// A finished run as saved on the phone: raw samples, so lines can be moved and
/// runs re-timed later without losing anything.
struct SavedRun: Codable, Identifiable {
    struct Car: Codable {
        var t: [Double] = []
        var v: [Double] = []
    }
    var id: String
    var day: String
    var courseId: String
    var fixes: [GPSFix]
    var car: [String: Car]
    var start: Double
    var finish: Double
    var cones = 0
    var skip = false
    var gpsName = ""
    /// When the camera was told to record and to stop, on the GPS clock, to find its clip.
    var cameraStart: Double?
    var cameraStop: Double?
    /// The clip's name on the camera, once its small copy is on the phone.
    var clip: String?
    /// The cues given during this run, to see later whether they helped.
    var cues: [Cue]?
    /// What Claude said about this run's video.
    var advice: VideoAdvice?

    var time: Double { finish - start }

    /// Where the car stood before it drove to the start line. The clock starts at the line,
    /// so this is not part of the run's time.
    struct Staging: Equatable {
        var spot: GPSFix
        /// Metres and seconds from there to the line, and the speed at the line in m/s.
        var metres: Double, seconds: Double, speed: Double
        /// Set if brake and gas were held together there: the rpm when that ended.
        var heldRPM: Double?
    }
    /// Bar and percent from which both pedals count as held.
    static let heldBrake = 5.0, heldGas = 10.0
    /// The last moment before `end` with the car standing and brake and gas held together.
    private func bothPedals(before end: Double) -> Double? {
        guard let brake = car[CarChannel.brake.rawValue], let gas = car[CarChannel.throttle.rawValue] else { return nil }
        for i in brake.t.indices.reversed() where brake.t[i] < end && brake.v[i] >= Self.heldBrake {
            // The two come in different packets, each about 16 times a second.
            guard let g = gas.t.indices.min(by: { abs(gas.t[$0] - brake.t[i]) < abs(gas.t[$1] - brake.t[i]) }),
                  abs(gas.t[g] - brake.t[i]) < 0.3, gas.v[g] >= Self.heldGas,
                  let f = fixes.last(where: { $0.time <= brake.t[i] }), brake.t[i] - f.time < 0.5, f.speed < RunDetector.stopSpeed else { continue }
            return brake.t[i]
        }
        return nil
    }
    /// Where brake and gas were held together, else where the car last stood.
    /// nil if the car didn't stop, or stopped too far away for it to be the staging spot.
    var staging: Staging? {
        let held = bothPedals(before: start)
        guard let line = fixes.firstIndex(where: { $0.time >= start }), line > 0,
              let i = held.flatMap({ h in fixes[..<line].lastIndex { $0.time <= h } }) ?? fixes[..<line].lastIndex(where: { $0.speed < 0.5 }) else { return nil }
        var far = 0.0
        for k in i..<line { far += CourseWalk.metres(fixes[k].lat, fixes[k].lon, fixes[k + 1].lat, fixes[k + 1].lon).far }
        guard far < 60 else { return nil }
        return Staging(spot: fixes[i], metres: far, seconds: start - fixes[i].time, speed: fixes[line].speed,
                       heldRPM: held.flatMap { h in car[CarChannel.rpm.rawValue].flatMap { r in r.t.isEmpty ? nil : Self.interp([h], r.t, r.v)[0] } })
    }

    /// The receiver sits in the middle of the car: half the width of an Audi TT.
    static let halfCar = 0.92
    /// Metres from the middle of the car to a cone at the closest moment of the run.
    /// Positive with the cone on the right, negative on the left.
    func offset(to m: CourseMark) -> Double? {
        let here = Gate(lat: m.lat, lon: m.lon, heading: 0)
        var least: Double?
        for i in fixes.indices.dropFirst() where fixes[i - 1].time >= start && fixes[i].time <= finish && fixes[i].time - fixes[i - 1].time < 0.5 {
            let p = here.position(fixes[i - 1]), q = here.position(fixes[i])
            let dx = q.across - p.across, dy = q.along - p.along, l2 = dx * dx + dy * dy
            let u = l2 > 0 ? min(1, max(0, -(p.across * dx + p.along * dy) / l2)) : 0
            let d = hypot(p.across + u * dx, p.along + u * dy)
            if d < abs(least ?? .infinity) {
                let left = dy * (p.across + u * dx) - dx * (p.along + u * dy) > 0
                least = left ? -d : d
            }
        }
        // Never closer than 15 m: a GPS hole, or a cone of another part of the lot.
        return least.flatMap { abs($0) < 15 ? $0 : nil }
    }

    /// How a run passed one cone of the walk.
    struct ConePass: Equatable {
        /// The side of the car the cone is on, once the runs show it by more than the GPS error.
        var side: ConeSide?
        /// Metres between the side of the car and the cone.
        var gap: Double?
        /// The same on the best run, if that is another one.
        var best: Double?
        /// How much farther out than on the best run.
        var wider: Double { gap.flatMap { g in best.map { g - $0 } } ?? 0 }
    }

    /// One for each cone, in the order of the walk.
    static func conePasses(_ walk: WalkedPath, run: SavedRun, runs: [SavedRun]) -> [ConePass] {
        let counted = runs.filter { !$0.skip }, best = counted.min { $0.time < $1.time }
        return walk.marks.map { m in
            let all = counted.compactMap { $0.offset(to: m) }
            let mean = all.isEmpty ? 0 : all.reduce(0, +) / Double(all.count)
            let side: ConeSide? = abs(mean) < max(halfCar, 1.5 * walk.accuracy) ? nil : mean > 0 ? .right : .left
            func gap(_ r: SavedRun) -> Double? {
                r.offset(to: m).map { max(0, (side == .right ? $0 : side == .left ? -$0 : abs($0)) - halfCar) }
            }
            return ConePass(side: side, gap: gap(run), best: best.flatMap { $0.id == run.id ? nil : gap($0) })
        }
    }

    /// How close a run came to each wall, at the closest point. The car never crosses a wall,
    /// so its side is the one it was on for most of it.
    static func wallPasses(_ walk: WalkedPath, run: SavedRun, runs: [SavedRun]) -> [ConePass] {
        let best = runs.filter { !$0.skip }.min { $0.time < $1.time }
        return (walk.walls ?? []).map { w in
            func pass(_ r: SavedRun) -> (side: ConeSide, gap: Double)? {
                let all = zip(w.lat, w.lon).compactMap { r.offset(to: CourseMark(lat: $0, lon: $1, at: 0)) }
                guard !all.isEmpty else { return nil }
                let right = all.filter { $0 > 0 }.count * 2 >= all.count
                return (right ? .right : .left, max(0, (all.map { right ? $0 : -$0 }.min() ?? 0) - halfCar))
            }
            let mine = pass(run)
            return ConePass(side: mine?.side, gap: mine?.gap, best: best.flatMap { $0.id == run.id ? nil : pass($0)?.gap })
        }
    }

    /// The run as the coach reads it (coach.js): 20 samples a second, starting
    /// exactly at the start line.
    func coachRun() -> [String: Any] {
        let hz = 20.0, n = Int(time * hz) + 1
        let grid = (0..<n).map { start + Double($0) / hz }
        let t = fixes.map(\.time), m = motion(grid)
        func at(_ y: [Double]) -> [Double] { Self.interp(grid, t, y) }
        var ch: [String: [Double]] = [
            "lat": at(fixes.map(\.lat)), "lon": at(fixes.map(\.lon)), "v": m.v,
            "ax": m.ax, "ay": m.ay,
        ]
        let names: [(String, CarChannel)] = [
            ("thr", .throttle), ("brk", .brake), ("steer", .steer), ("can_v", .speed), ("rpm", .rpm), ("abs", .abs),
            ("lock", .lock), ("wfl", .wheelFL), ("wfr", .wheelFR), ("wrl", .wheelRL), ("wrr", .wheelRR),
            ("cool", .coolant), ("oil", .oil),
        ]
        for (key, c) in names {
            guard let s = car[c.rawValue], covers(s.t) else { continue }
            // A channel that never moves isn't on the bus. ABS at zero is a real answer.
            if c != .abs, s.v.min() == s.v.max() { continue }
            ch[key] = Self.interp(grid, s.t, s.v)
        }
        var gaps: [[Int]] = []
        for i in fixes.indices.dropFirst() where t[i] - t[i - 1] > 0.5 && t[i] > start && t[i - 1] < finish {
            gaps.append([max(0, Int((t[i - 1] - start) * hz)), min(n - 1, Int(((t[i] - start) * hz).rounded(.up)))])
        }
        let inside = fixes.filter { $0.time >= start && $0.time <= finish }.count
        return ["id": id, "name": "", "lap": 0, "time": (time * 1000).rounded() / 1000,
                "rate": (Double(inside) / time).rounded(), "startMs": (start * 1000).rounded(), "track": courseId,
                "file": "", "cones": cones, "skip": skip, "ch": ch, "gaps": gaps]
    }

    /// The channel was alive for the whole run, without a hole of over a second.
    /// Speed (m/s) and acceleration (g, forward and to the left) at evenly spaced times.
    func motion(_ grid: [Double]) -> (v: [Double], ax: [Double], ay: [Double]) {
        let t = fixes.map(\.time), n = grid.count, step = n > 1 ? grid[1] - grid[0] : 1
        let v = Self.interp(grid, t, fixes.map(\.speed))
        // Unwrap the heading before differentiating, or 359 -> 1 reads as a spin.
        var h: [Double] = []
        for f in fixes {
            guard let last = h.last else { h.append(f.heading); continue }
            h.append(last + (f.heading - last).remainder(dividingBy: 360))
        }
        let heading = Self.interp(grid, t, h)
        func rate(_ a: [Double], _ i: Int) -> Double {
            let lo = max(0, i - 2), hi = min(n - 1, i + 2)
            return hi > lo ? (a[hi] - a[lo]) / (step * Double(hi - lo)) : 0
        }
        // Left-hand corners are positive, as in RaceChrono's exports.
        return (v, (0..<n).map { rate(v, $0) / 9.80665 }, (0..<n).map { -v[$0] * rate(heading, $0) * .pi / 180 / 9.80665 })
    }

    func covers(_ t: [Double]) -> Bool {
        let s = t.filter { $0 > start - 1 && $0 < finish + 1 }
        guard let a = s.first, let b = s.last, a < start + 1, b > finish - 1 else { return false }
        return zip(s, s.dropFirst()).allSatisfy { $1 - $0 < 1.5 }
    }

    static func interp(_ q: [Double], _ x: [Double], _ y: [Double]) -> [Double] {
        guard let x0 = x.first, let x1 = x.last else { return q.map { _ in 0 } }
        var j = 0
        return q.map { v in
            if v <= x0 { return y[0] }
            if v >= x1 { return y[y.count - 1] }
            while j < x.count - 2, x[j + 1] < v { j += 1 }
            let d = x[j + 1] - x[j]
            return d > 0 ? y[j] + (y[j + 1] - y[j]) * (v - x[j]) / d : y[j + 1]
        }
    }

    /// RaceChrono's CSV v3 layout, so the run still opens in the web coach and in
    /// any tool that already reads those exports.
    func raceChronoCSV() -> String {
        let r = coachRun()
        guard let ch = r["ch"] as? [String: [Double]], let v = ch["v"] else { return "" }
        let cols: [(String, String, String, String)] = [
            ("latitude", "deg", "100: gps", "lat"), ("longitude", "deg", "100: gps", "lon"), ("speed", "m/s", "100: gps", "v"),
            ("longitudinal_acc", "G", "calc", "ax"), ("lateral_acc", "G", "calc", "ay"),
            ("accelerator_pos", "%", "200: canbus", "thr"), ("brake_pressure", "bar", "200: canbus", "brk"),
            ("steering_angle", "deg", "200: canbus", "steer"), ("vehicle_speed", "km/h", "200: canbus", "can_v"),
            ("rpm", "rpm", "200: canbus", "rpm"), ("abs_active", "", "200: canbus", "abs"), ("haldex_lock", "%", "200: canbus", "lock"),
            ("wheel_speed_fl", "km/h", "200: canbus", "wfl"), ("wheel_speed_fr", "km/h", "200: canbus", "wfr"),
            ("wheel_speed_rl", "km/h", "200: canbus", "wrl"), ("wheel_speed_rr", "km/h", "200: canbus", "wrr"),
            ("coolant_temp", "C", "200: canbus", "cool"), ("engine_oil_temp", "C", "200: canbus", "oil"),
        ].filter { ch[$0.3] != nil }
        var out = "This file is created by OpenHaldex\nFormat,3\nTrack name,\(courseId)\n\n"
        out += (["timestamp", "fragment_id", "lap_number", "elapsed_time", "device_update_rate"] + cols.map(\.0)).joined(separator: ",") + "\n"
        out += (["unix time", "", "", "s", "Hz"] + cols.map(\.1)).joined(separator: ",") + "\n"
        out += (["", "", "", "", "100: gps"] + cols.map(\.2)).joined(separator: ",") + "\n"
        let rate = r["rate"] as? Double ?? 0
        // The last row repeats the final values at the finish line itself, so the lap time is exact.
        for k in 0...v.count {
            let i = min(k, v.count - 1), e = min(Double(k) / 20, time)
            if k == v.count, time - Double(i) / 20 < 0.001 { break }
            var row = [String(format: "%.3f", start + e), "0", "1", String(format: "%.3f", e), String(format: "%.0f", rate)]
            for c in cols { row.append(String(format: c.3 == "lat" || c.3 == "lon" ? "%.7f" : "%.3f", ch[c.3]![i])) }
            out += row.joined(separator: ",") + "\n"
        }
        return out
    }
}
