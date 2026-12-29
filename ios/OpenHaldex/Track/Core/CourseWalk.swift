import Foundation

/// A cone or spot worth remembering, set on the course walk.
struct CourseMark: Codable, Equatable, Identifiable {
    var lat: Double
    var lon: Double
    var note = ""
    /// Metres from the start along the walked path.
    var at: Double
    /// How well the receiver knew its position at the cone, in metres.
    var hAcc: Double?
    /// The side of the car the cone was on in the runs, once they show it.
    var side: ConeSide?
    var id: Double { at }
}

enum ConeSide: String, Codable { case left, right }

/// Everything received on a walk, to work out the path again later.
struct WalkRecord: Codable, Equatable {
    var course: String
    var fixes: [GPSFix]
}

/// The course as walked: a point about every metre.
struct WalkedPath: Codable, Equatable {
    var lat: [Double]
    var lon: [Double]
    var marks: [CourseMark] = []
    /// How well the receiver knew its position on the walk, in metres.
    var accuracy: Double

    var length: Double { zip(lat.indices.dropFirst(), lat.indices).reduce(0) { $0 + CourseWalk.metres(lat[$1.1], lon[$1.1], lat[$1.0], lon[$1.0]).far } }

    /// As if driven, to move the lines along it.
    var pass: Pass {
        Pass(fixes: lat.indices.map { i in
            let a = max(0, i - 4), b = min(lat.count - 1, i + 4)
            return GPSFix(time: Double(i), lat: lat[i], lon: lon[i], speed: 1,
                          heading: CourseWalk.metres(lat[a], lon[a], lat[b], lon[b]).heading, hAcc: accuracy, sats: 0, good: true)
        })
    }
}

/// Turns a walk with the GPS receiver in hand into a course. At the start, at each
/// key cone and at the finish the person taps and holds the receiver still for a
/// moment; the mean of those seconds is steadier than one fix.
struct CourseWalk {
    private(set) var fixes: [GPSFix] = []
    private(set) var start: GPSFix?
    private var startCount = 0
    private(set) var marks: [(count: Int, spot: GPSFix, note: String)] = []

    static func metres(_ lat0: Double, _ lon0: Double, _ lat1: Double, _ lon1: Double) -> (far: Double, heading: Double) {
        let r = 6371000 * Double.pi / 180, north = (lat1 - lat0) * r, east = (lon1 - lon0) * cos(lat0 * .pi / 180) * r
        let h = atan2(east, north) * 180 / .pi
        return (hypot(east, north), h < 0 ? h + 360 : h)
    }

    mutating func push(_ f: GPSFix) {
        guard f.good, f.time > (fixes.last?.time ?? 0) else { return }
        fixes.append(f)
    }

    /// Where the receiver was held since fix number `from`.
    private func spot(from: Int) -> GPSFix? {
        guard from < fixes.count else { return nil }
        let held = fixes[from...], n = Double(held.count)
        var f = held.last!
        f.lat = held.map(\.lat).reduce(0, +) / n
        f.lon = held.map(\.lon).reduce(0, +) / n
        f.hAcc = held.map(\.hAcc).max()!
        return f
    }

    mutating func setStart(heldFrom i: Int) -> Bool {
        guard let s = spot(from: i) else { return false }
        start = s
        startCount = fixes.count
        marks = []
        return true
    }
    mutating func addMark(heldFrom i: Int) -> Bool {
        guard start != nil, let s = spot(from: i) else { return false }
        marks.append((fixes.count, s, ""))
        return true
    }
    mutating func note(_ i: Int, _ text: String) { if marks.indices.contains(i) { marks[i].note = text } }
    mutating func removeMark(_ i: Int) { if marks.indices.contains(i) { marks.remove(at: i) } }

    /// The path up to now, or to the finish if it was held there. Averaged over 2 s,
    /// one point per metre, so standing around to look at a cone makes no knot.
    func path(finishHeldFrom end: Int? = nil) -> WalkedPath? {
        guard let start, fixes.count > startCount, let to = spot(from: end ?? fixes.count - 1) else { return nil }
        let walked = Array(fixes[startCount..<max(startCount + 1, end ?? fixes.count)])
        var lat = [start.lat], lon = [start.lon], fixAt = [startCount], lo = 0, hi = 0
        var sumLat = 0.0, sumLon = 0.0
        for i in walked.indices {
            while hi < walked.count, walked[hi].time <= walked[i].time + 1 { sumLat += walked[hi].lat; sumLon += walked[hi].lon; hi += 1 }
            while walked[lo].time < walked[i].time - 1 { sumLat -= walked[lo].lat; sumLon -= walked[lo].lon; lo += 1 }
            let a = sumLat / Double(hi - lo), b = sumLon / Double(hi - lo)
            if Self.metres(lat.last!, lon.last!, a, b).far >= 1 { lat.append(a); lon.append(b); fixAt.append(startCount + i) }
        }
        while lat.count > 1, Self.metres(lat.last!, lon.last!, to.lat, to.lon).far < 1 { lat.removeLast(); lon.removeLast(); fixAt.removeLast() }
        lat.append(to.lat); lon.append(to.lon); fixAt.append(fixes.count)

        var along = [0.0]
        for i in lat.indices.dropFirst() { along.append(along[i - 1] + Self.metres(lat[i - 1], lon[i - 1], lat[i], lon[i]).far) }
        let sorted = walked.map(\.hAcc).sorted()
        var out = WalkedPath(lat: lat, lon: lon, accuracy: sorted[sorted.count / 2])
        for m in marks {
            var at = along[fixAt.lastIndex { $0 <= m.count } ?? 0]
            // Two cones from one spot still are two cones.
            while out.marks.contains(where: { $0.at == at }) { at += 0.01 }
            out.marks.append(CourseMark(lat: m.spot.lat, lon: m.spot.lon, note: m.note, at: at, hAcc: m.spot.hAcc))
        }
        return out
    }

    /// The lines stand across the first and the last stretch of the path.
    static func course(_ p: WalkedPath, id: String) -> Course? {
        guard p.length > 100, p.lat.count > 20 else { return nil }
        let n = p.lat.count - 1, k = min(10, n / 2)
        let out = metres(p.lat[0], p.lon[0], p.lat[k], p.lon[k]), into = metres(p.lat[n - k], p.lon[n - k], p.lat[n], p.lon[n])
        return Course(id: id, start: Gate(lat: p.lat[0], lon: p.lon[0], heading: out.heading),
                      finish: Gate(lat: p.lat[n], lon: p.lon[n], heading: into.heading), walk: p)
    }

    enum Fit: Equatable {
        /// These lines time the run.
        case good(Course)
        /// The start fits, but the car never got to the finish.
        case unfinished
    }
    /// The first run on a walked course didn't cross both lines. Were the lines off, or was it the run?
    static func refit(_ c: Course, to pass: Pass) -> Fit? {
        let f = pass.fixes
        let startFits = f.indices.dropFirst().contains { c.start.crossing(f[$0 - 1], f[$0]) != nil }
        let nearFinish = f.contains { $0.speed > 5 && c.finish.distance($0) < 30 }
        if startFits, !nearFinish { return .unfinished }
        guard var new = CourseBuilder.guess(from: pass, id: c.id) else { return nil }
        new.walk = c.walk
        var mixed = new
        if startFits { mixed.start = c.start }
        if CourseBuilder.cut(pass, mixed) != nil { return .good(mixed) }
        return CourseBuilder.cut(pass, new) != nil ? .good(new) : nil
    }
}
