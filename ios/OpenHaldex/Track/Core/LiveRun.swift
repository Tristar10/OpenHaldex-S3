import Foundation

/// What the live page shows: where the car is, and what the run detector is doing and why.
struct LiveRun: Equatable {
    enum Phase: Equatable {
        /// Satellites, if the receiver is connected at all.
        case noGPS(Int?)
        /// No course yet: the first drive sets the lines.
        case firstRun
        /// Metres to the start line.
        case toStart(Double)
        /// Too far past the line to start from there.
        case pastStart
        case ready
        case running
        case finished
        case dropped(RunDetector.Drop)
    }
    /// The car just went over the start line in a way that starts no run.
    enum Miss: Equatable { case wrongWay, tooSlow, beside }

    private(set) var phase = Phase.noGPS(nil)
    private(set) var miss: Miss?
    /// Seconds since the start line; stands at the finish time afterwards.
    private(set) var time = 0.0
    /// Seconds behind (positive) the best run at the same place.
    private(set) var gap: Double?
    private(set) var fix: GPSFix?

    static let readyWithin = 30.0
    /// How long a result stays when the car doesn't go back to the start.
    static let keep = 60.0

    private var pace: PaceLine?
    private var startedAt: Double?
    private var endedAt: Double?
    private var missedAt: Double?
    private var last: GPSFix?

    /// The run to beat.
    mutating func against(_ best: SavedRun?) { if phase != .running { pace = best.flatMap(PaceLine.init) } }

    /// Call with every fix, after the detector had it.
    mutating func push(_ f: GPSFix, _ d: RunDetector, _ event: RunDetector.Event?) {
        guard f.good else {
            if phase != .running, !done(f.time) { phase = .noGPS(f.sats) }
            return
        }
        defer { last = f }
        fix = f
        switch event {
        case .launched:
            startedAt = d.startedAt ?? f.time
            endedAt = nil
            phase = .running
            miss = nil
            gap = nil
            pace?.restart()
        case .finished:
            if phase != .finished { phase = .finished; endedAt = f.time }
            return
        case .abandoned:
            phase = .dropped(d.dropped ?? .stopped)
            endedAt = f.time
            gap = nil
            return
        case nil: break
        }
        if d.state == .running {
            if let t = d.finishedAt, let s = startedAt {
                // On the line, not when the detector is done 3 s later.
                if phase != .finished { phase = .finished; endedAt = f.time; time = t - s; gap = pace.map { time - $0.time } }
                return
            }
            phase = .running
            time = f.time - (startedAt ?? f.time)
            if let g = pace?.gap(f, time) { gap = g }
            return
        }
        guard let c = d.course else {
            if !done(f.time) { phase = .firstRun }
            return
        }
        note(f, c)
        let p = c.start.position(f), inLane = abs(p.across) <= c.start.halfWidth
        let near: Phase? = inLane && p.along < StartClock.past && p.along > -Self.readyWithin ? .ready : inLane && p.along >= StartClock.past && p.along < 20 ? .pastStart : nil
        // The finish can be next to the start, so the result stays for a moment in any case.
        if done(f.time), near != .ready || f.time - (endedAt ?? 0) < 8 { return }
        endedAt = nil
        phase = near ?? .toStart(c.start.distance(f))
    }

    /// Nothing has come from the receiver for a while.
    mutating func silent() { if phase != .running { phase = .noGPS(nil); miss = nil } }

    /// The time the run was saved with.
    mutating func result(_ run: SavedRun) {
        phase = .finished
        endedAt = last?.time ?? run.finish
        time = run.time
        gap = pace.map { run.time - $0.time }
    }

    private func done(_ t: Double) -> Bool { endedAt.map { t - $0 < Self.keep } ?? false }

    private mutating func note(_ f: GPSFix, _ c: Course) {
        if let t = missedAt, f.time - t > 10 { miss = nil; missedAt = nil }
        guard let l = last, f.time - l.time < 1 else { return }
        let a = c.start.position(l), b = c.start.position(f), side = abs(b.across)
        let inLane = side <= c.start.halfWidth
        guard f.speed > 1, side < c.start.halfWidth + 10 else { return }
        if inLane, a.along >= 0, b.along < 0 { miss = .wrongWay }
        else if !inLane, a.along < 0, b.along >= 0 { miss = .beside }
        // Up to here it could still have sped up.
        else if inLane, a.along < 10, b.along >= 10 { miss = .tooSlow }
        else { return }
        missedAt = f.time
    }
}

/// Another run by place: how long it took to get here.
struct PaceLine: Equatable {
    let time: Double
    private let origin: Gate
    private let x: [Double], y: [Double], t: [Double], s: [Double]
    private var at = 0, last: Double?

    init?(_ run: SavedRun) {
        guard let first = run.fixes.first(where: { $0.time >= run.start }) else { return nil }
        origin = Gate(lat: first.lat, lon: first.lon, heading: 0)
        var x: [Double] = [], y: [Double] = [], t: [Double] = [], s: [Double] = []
        for f in run.fixes where f.good && f.time >= run.start && f.time <= run.finish + 1 {
            let p = origin.position(f), step = x.isEmpty ? 0 : hypot(p.across - x.last!, p.along - y.last!)
            guard x.isEmpty || step > 0.3 else { continue }
            x.append(p.across); y.append(p.along); t.append(f.time - run.start); s.append((s.last ?? 0) + step)
        }
        guard x.count > 20 else { return nil }
        (self.x, self.y, self.t, self.s) = (x, y, t, s)
        time = run.time
    }

    mutating func restart() { at = 0; last = nil }

    /// Seconds behind (positive) that run. nil away from its line.
    mutating func gap(_ f: GPSFix, _ elapsed: Double) -> Double? {
        let p = origin.position(f), reach = max(15, (last.map { f.time - $0 } ?? 0) * 45)
        last = f.time
        var best = Double.infinity, when = 0.0, j = at, found = at
        // Only just ahead, so a course that crosses itself can't jump.
        while j < x.count - 1, s[j] < s[at] + reach {
            let dx = x[j + 1] - x[j], dy = y[j + 1] - y[j], l2 = max(dx * dx + dy * dy, 1e-9)
            let u = max(0, min(1, ((p.across - x[j]) * dx + (p.along - y[j]) * dy) / l2))
            let d = hypot(p.across - x[j] - u * dx, p.along - y[j] - u * dy)
            if d < best { best = d; found = j; when = t[j] + (t[j + 1] - t[j]) * u }
            j += 1
        }
        guard best < 12 else { return nil }
        at = found
        return elapsed - when
    }
}

/// The course and the car on one map, in metres with north up.
struct LiveMap: Equatable {
    struct Box: Equatable { var x0: Double, y0: Double, x1: Double, y1: Double }
    private let origin: Gate
    private(set) var line: [OverlayPoint] = []
    private(set) var cones: [OverlayPoint] = []
    private(set) var walls: [[OverlayPoint]] = []
    /// Both ends of each timing line.
    private(set) var start: [OverlayPoint] = [], finish: [OverlayPoint] = []

    /// `run`: its driven line is better than the walked one.
    init?(_ c: Course?, run: SavedRun?) {
        guard let c else { return nil }
        origin = Gate(lat: c.start.lat, lon: c.start.lon, heading: 0)
        if let run {
            for f in run.fixes where f.good && f.time >= run.start && f.time <= run.finish {
                let p = point(f.lat, f.lon)
                if line.last.map({ hypot(p.x - $0.x, p.y - $0.y) > 2 }) ?? true { line.append(p) }
            }
        } else if let w = c.walk { line = zip(w.lat, w.lon).map(point) }
        cones = (c.walk?.marks ?? []).map { point($0.lat, $0.lon) }
        walls = (c.walk?.walls ?? []).map { zip($0.lat, $0.lon).map(point) }
        start = ends(c.start)
        finish = ends(c.finish)
    }

    func point(_ lat: Double, _ lon: Double) -> OverlayPoint {
        let p = origin.position(GPSFix(time: 0, lat: lat, lon: lon, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
        return OverlayPoint(p.across, p.along)
    }
    private func ends(_ g: Gate) -> [OverlayPoint] {
        let c = point(g.lat, g.lon), h = g.heading * .pi / 180
        return [-8.0, 8].map { OverlayPoint(c.x + $0 * cos(h), c.y - $0 * sin(h)) }
    }

    /// What to show: the course, and the car while it is within 400 m. In steps of 20 m, so the map
    /// doesn't move with every position.
    func box(_ car: OverlayPoint?) -> Box {
        let all = line + cones + walls.flatMap { $0 } + start + finish
        var b = Box(x0: all.map(\.x).min()!, y0: all.map(\.y).min()!, x1: all.map(\.x).max()!, y1: all.map(\.y).max()!)
        if let c = car, c.x > b.x0 - 400, c.x < b.x1 + 400, c.y > b.y0 - 400, c.y < b.y1 + 400 {
            b = Box(x0: min(b.x0, c.x), y0: min(b.y0, c.y), x1: max(b.x1, c.x), y1: max(b.y1, c.y))
        }
        return Box(x0: (b.x0 / 20).rounded(.down) * 20, y0: (b.y0 / 20).rounded(.down) * 20, x1: (b.x1 / 20).rounded(.up) * 20, y1: (b.y1 / 20).rounded(.up) * 20)
    }
}
