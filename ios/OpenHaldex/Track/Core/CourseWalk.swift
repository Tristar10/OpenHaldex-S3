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
    /// How far the position wandered in the second before the tap, in metres.
    var drift: Double?
    /// The side of the car the cone was on in the runs, once they show it.
    var side: ConeSide?
    /// What it was recorded as. nil in courses saved before there was a choice.
    var kind: ConeKind?
    var id: Double { at }
}

/// The side of the car a cone has to be on, or one of a slalom.
enum ConeKind: String, Codable, CaseIterable {
    case left, slalom, right
    var side: ConeSide? { self == .left ? .left : self == .right ? .right : nil }
}

/// A row of cones the car must not cross, recorded by walking along it: a point about every metre.
struct ConeWall: Codable, Equatable, Identifiable {
    var lat: [Double]
    var lon: [Double]
    /// Metres from the start along the walked path to its first cone.
    var at: Double
    var id: Double { at }

    var length: Double { lat.indices.dropFirst().reduce(0) { $0 + CourseWalk.metres(lat[$1 - 1], lon[$1 - 1], lat[$1], lon[$1]).far } }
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
    /// nil in courses saved before there were walls.
    var walls: [ConeWall]?
    /// How well the receiver knew its position on the walk, in metres.
    var accuracy: Double

    var length: Double { zip(lat.indices.dropFirst(), lat.indices).reduce(0) { $0 + CourseWalk.metres(lat[$1.1], lon[$1.1], lat[$1.0], lon[$1.0]).far } }

    /// The straight distance from one cone to the next, instead of counting steps.
    struct Spacing: Equatable {
        var metres: Double
        /// In a row of cones: how much shorter (negative) or longer than the spacing before.
        var change: Double?
    }
    /// About one step. Two cones recorded shortly after each other share most of the GPS
    /// error, so a smaller change is noise.
    static let spacingChange = 0.9
    /// For each cone the spacing from the one before; nil for the first.
    var spacings: [Spacing?] {
        var out: [Spacing?] = [], heading = 0.0, reference: Double?
        for i in marks.indices {
            guard i > 0 else { out.append(nil); continue }
            let d = CourseWalk.metres(marks[i - 1].lat, marks[i - 1].lon, marks[i].lat, marks[i].lon)
            var s = Spacing(metres: d.far)
            // Recorded as a slalom, or in a straight row when nobody said.
            let slalom = marks[i].kind == .slalom && marks[i - 1].kind == .slalom
            let row = i > 1 && (marks[i].kind == nil ? abs((d.heading - heading).remainder(dividingBy: 360)) < 25 : slalom && marks[i - 2].kind == .slalom)
            if row, let r = reference, (6...40).contains(d.far), (0.5...2).contains(d.far / r) {
                // Against the last spacing that counted, so a slow squeeze shows up too.
                if abs(d.far - r) >= Self.spacingChange { s.change = d.far - r; reference = d.far }
            } else {
                reference = (6...40).contains(d.far) ? d.far : nil
            }
            heading = d.heading
            out.append(s)
        }
        return out
    }

    /// As if driven, to move the lines along it.
    var pass: Pass {
        Pass(fixes: lat.indices.map { i in
            let a = max(0, i - 4), b = min(lat.count - 1, i + 4)
            return GPSFix(time: Double(i), lat: lat[i], lon: lon[i], speed: 1,
                          heading: CourseWalk.metres(lat[a], lon[a], lat[b], lon[b]).heading, hAcc: accuracy, sats: 0, good: true)
        })
    }
}

/// Turns a walk with the GPS receiver in hand into a course: a tap at the start, at
/// each cone and at the finish records the position right then.
struct CourseWalk {
    private(set) var fixes: [GPSFix] = []
    private(set) var start: GPSFix?
    private var startCount = 0
    private(set) var marks: [(count: Int, spot: GPSFix, drift: Double?, note: String, kind: ConeKind?)] = []
    /// Walls by the fixes between their two taps. The last one has no end while it is being walked.
    private(set) var walls: [(from: Int, to: Int?)] = []
    var inWall: Bool { walls.last.map { $0.to == nil } ?? false }

    /// How far the position wandered in the last second: the largest distance between
    /// any two fixes, in metres. nil until there is a second without a hole.
    var drift: Double? {
        guard let last = fixes.last else { return nil }
        var near: [(east: Double, north: Double)] = [], out = 0.0
        let north = 6371000 * Double.pi / 180, east = north * cos(last.lat * .pi / 180)
        for i in fixes.indices.reversed() {
            if i < fixes.count - 1, fixes[i + 1].time - fixes[i].time > 0.5 { return nil }
            let p = (east: (fixes[i].lon - last.lon) * east, north: (fixes[i].lat - last.lat) * north)
            for q in near { out = max(out, hypot(p.east - q.east, p.north - q.north)) }
            near.append(p)
            if last.time - fixes[i].time >= 0.99 { return out }
        }
        return nil
    }

    static func metres(_ lat0: Double, _ lon0: Double, _ lat1: Double, _ lon1: Double) -> (far: Double, heading: Double) {
        let r = 6371000 * Double.pi / 180, north = (lat1 - lat0) * r, east = (lon1 - lon0) * cos(lat0 * .pi / 180) * r
        let h = atan2(east, north) * 180 / .pi
        return (hypot(east, north), h < 0 ? h + 360 : h)
    }

    mutating func push(_ f: GPSFix) {
        guard f.good, f.time > (fixes.last?.time ?? 0) else { return }
        fixes.append(f)
    }

    mutating func setStart() -> Bool {
        guard let s = fixes.last else { return false }
        start = s
        startCount = fixes.count
        marks = []
        walls = []
        return true
    }
    mutating func addMark(_ kind: ConeKind? = nil) -> Bool {
        guard start != nil, let s = fixes.last else { return false }
        marks.append((fixes.count, s, drift, "", kind))
        return true
    }
    /// At the first cone of the wall, and again at its last one.
    mutating func wallTap() -> Bool {
        guard start != nil, !fixes.isEmpty else { return false }
        if inWall { walls[walls.count - 1].to = fixes.count - 1 } else { walls.append((fixes.count - 1, nil)) }
        return true
    }
    mutating func removeWall() { _ = walls.popLast() }
    mutating func note(_ i: Int, _ text: String) { if marks.indices.contains(i) { marks[i].note = text } }
    mutating func kind(_ i: Int, _ k: ConeKind) { if marks.indices.contains(i) { marks[i].kind = k } }
    mutating func removeMark(_ i: Int) { if marks.indices.contains(i) { marks.remove(at: i) } }

    /// The line of the course up to now, without the way to a cone or a wall and back (WalkLine). Averaged over 2 s,
    /// one point per metre, so standing around to look at a cone makes no knot.
    func path() -> WalkedPath? {
        guard let start, fixes.count > startCount, let to = fixes.last else { return nil }
        let walked = Array(fixes[startCount...])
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

        let flat = zip(lat, lon).map { Gate(lat: start.lat, lon: start.lon, heading: 0).position(GPSFix(time: 0, lat: $0, lon: $1, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true)) }
        let line = WalkLine.keep(flat.map(\.across), flat.map(\.along))
        lat = WalkLine.rounded(line.points.map { lat[$0] }, cuts: line.cuts)
        lon = WalkLine.rounded(line.points.map { lon[$0] }, cuts: line.cuts)
        fixAt = line.points.map { fixAt[$0] }

        var along = [0.0]
        for i in lat.indices.dropFirst() { along.append(along[i - 1] + Self.metres(lat[i - 1], lon[i - 1], lat[i], lon[i]).far) }
        let sorted = walked.map(\.hAcc).sorted()
        var out = WalkedPath(lat: lat, lon: lon, accuracy: sorted[sorted.count / 2])
        for m in marks {
            var at = along[fixAt.lastIndex { $0 <= m.count } ?? 0]
            // Two cones from one spot still are two cones.
            while out.marks.contains(where: { $0.at == at }) { at += 0.01 }
            out.marks.append(CourseMark(lat: m.spot.lat, lon: m.spot.lon, note: m.note, at: at, hAcc: m.spot.hAcc, drift: m.drift, kind: m.kind))
        }
        let done = walls.compactMap { w -> ConeWall? in
            let from = max(w.from, startCount - 1), to = w.to ?? fixes.count - 1
            guard to > from else { return nil }
            var wall = ConeWall(lat: [fixes[from].lat], lon: [fixes[from].lon], at: along[fixAt.lastIndex { $0 <= from } ?? 0])
            // Averaged over half a second: a hand sways, a wall doesn't.
            for i in from...to {
                let near = fixes[max(from, i - 6)...min(to, i + 6)], n = Double(near.count)
                let a = near.reduce(0) { $0 + $1.lat } / n, b = near.reduce(0) { $0 + $1.lon } / n
                if Self.metres(wall.lat.last!, wall.lon.last!, a, b).far >= 1 { wall.lat.append(a); wall.lon.append(b) }
            }
            if wall.lat.count > 1, Self.metres(wall.lat.last!, wall.lon.last!, fixes[to].lat, fixes[to].lon).far < 0.5 { wall.lat.removeLast(); wall.lon.removeLast() }
            wall.lat.append(fixes[to].lat); wall.lon.append(fixes[to].lon)
            return wall
        }
        if !done.isEmpty { out.walls = done }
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
