import Foundation

/// A timing line on the ground: a point, the direction the car crosses it, and
/// how far to each side still counts.
struct Gate: Codable, Equatable {
    var lat: Double
    var lon: Double
    var heading: Double
    var halfWidth = 12.0

    /// Metres past the line (along) and to the right of its centre (across).
    func position(_ f: GPSFix) -> (along: Double, across: Double) {
        let k = cos(lat * .pi / 180), r = 6371000 * Double.pi / 180
        let east = (f.lon - lon) * k * r, north = (f.lat - lat) * r
        let h = heading * .pi / 180
        return (east * sin(h) + north * cos(h), east * cos(h) - north * sin(h))
    }

    func distance(_ f: GPSFix) -> Double {
        let p = position(f)
        return hypot(p.along, p.across)
    }

    /// The moment the car crossed between two fixes, if it did, in the right direction.
    func crossing(_ a: GPSFix, _ b: GPSFix) -> Double? {
        // Across a GPS hole the straight line between fixes is a guess, not a measurement.
        guard b.time > a.time, b.time - a.time < 1 else { return nil }
        let p = position(a), q = position(b)
        guard p.along < 0, q.along >= 0 else { return nil }
        let u = -p.along / (q.along - p.along)
        guard abs(p.across + u * (q.across - p.across)) <= halfWidth else { return nil }
        return a.time + u * (b.time - a.time)
    }
}

/// The start and finish of one course.
struct Course: Codable, Equatable {
    var id: String
    var start: Gate
    var finish: Gate
    /// Set if the lines come from the course walk and not from the first run.
    var walk: WalkedPath?

    /// A finish sooner than this after the start is another part of the course passing by. On a short walked
    /// course in an empty lot the real finish can come sooner than 15 s.
    var minSeconds: Double { walk.map { min(RunDetector.minSeconds, max(5, $0.length / 20)) } ?? RunDetector.minSeconds }
}

/// Finds the moment a run starts. Usually that is where the car crosses the line at speed. With the car waiting on
/// the line, or a little past it by the GPS, it is when the car sets off: the position wanders
/// by a few feet, and then nothing crosses the line any more.
struct StartClock {
    private var at: Double?

    /// The start time, once the car is on its way.
    mutating func push(_ a: GPSFix, _ f: GPSFix, _ g: Gate) -> Double? {
        let p = g.position(f)
        if let t = g.crossing(a, f) { at = t }
        else if p.along < 0 || p.along > 10 || abs(p.across) > g.halfWidth { at = nil }
        else if f.speed < 0.5, p.along < Self.past { at = f.time }
        return f.speed > RunDetector.carSpeed && p.along > g.position(a).along ? at : nil
    }
    /// Metres past the line that still count as waiting on it.
    static let past = 5.0
}

/// One drive from standing still to standing still that was fast enough to be a run.
struct Pass: Equatable {
    var fixes: [GPSFix]
    var start: Double { fixes.first?.time ?? 0 }
}

/// Watches the GPS and says when a run starts and ends, with nothing to press.
///
/// Before a course is known, a run is any drive between two standstills that gets
/// up to autocross speed for long enough. The first one sets the start and
/// finish lines, and from then on the lines decide.
struct RunDetector {
    enum Event: Equatable {
        case launched           // moving at speed: start the camera
        case finished(Pass)     // run complete
        case abandoned          // launched, but it wasn't a run
    }
    enum State: Equatable { case waiting, running }
    /// Why a started run got no time.
    enum Drop: Equatable { case stopped, tooLong, tooShort, noGPS }

    static let stopSpeed = 1.5, launchSpeed = 6.0, runSpeed = 11.0
    /// Faster than anyone walks over the line with the receiver in a pocket.
    static let carSpeed = 2.2
    static let afterFinish = 3.0
    static let minSeconds = 15.0, maxSeconds = 240.0

    var course: Course?
    private(set) var state = State.waiting
    private var buffer: [GPSFix] = []
    private var stoppedSince: Double?
    private var launchedAt: Double?
    private var fastSeconds = 0.0
    private var clock = StartClock()
    private var crossedStart = false
    /// When the car crossed the lines, on the GPS clock. Without a course the start is the launch.
    private(set) var startedAt: Double?
    private(set) var finishedAt: Double?
    private(set) var dropped: Drop?

    init(course: Course? = nil) { self.course = course }

    /// Where the car stood before an earlier run on this course.
    var staging: GPSFix?
    /// Metres from the staging spot, and from the start line while that spot isn't known.
    static let stagingRadius = 10.0, firstRadius = 20.0

    /// Pulling up to the staging spot: time to start the camera.
    func staged(_ f: GPSFix) -> Bool {
        guard let c = course, state == .waiting, f.speed < 4 else { return false }
        guard let s = staging else { return c.start.distance(f) < Self.firstRadius }
        if Gate(lat: s.lat, lon: s.lon, heading: 0).distance(f) < Self.stagingRadius { return true }
        // Missed that circle but already nearer to the line than the car stood last time.
        let p = c.start.position(f)
        return p.along <= 0 && p.along > c.start.position(s).along && abs(p.across) < c.start.halfWidth
    }

    mutating func push(_ f: GPSFix) -> Event? {
        guard f.good else { return nil }
        if let last = buffer.last {
            guard f.time > last.time else { return nil }
            // The receiver was gone for long enough that this is a different drive.
            if f.time - last.time > 20 { let was = state; if was == .running { dropped = .noGPS }; reset(); buffer = [f]; return was == .running ? .abandoned : nil }
        }
        let prev = buffer.last
        buffer.append(f)

        switch state {
        case .waiting:
            // Keep only the current drive, plus a few seconds of standing before it.
            if f.speed < 0.5 {
                buffer.removeAll { $0.time < f.time - 3 }
            } else if let first = buffer.first, f.time - first.time > Self.maxSeconds {
                buffer.removeAll { $0.time < f.time - 30 }
            }
            var crossed: Double?
            if let c = course, let prev { crossed = clock.push(prev, f, c.start) }
            let atLine = crossed != nil
            // With a course, driving around the paddock is not a launch: only the start line is.
            if atLine || (course == nil && f.speed >= Self.launchSpeed) {
                state = .running
                launchedAt = f.time
                startedAt = crossed ?? f.time
                dropped = nil
                crossedStart = atLine
                fastSeconds = 0
                stoppedSince = nil
                finishedAt = nil
                return .launched
            }
            return nil

        case .running:
            if let prev, f.speed > Self.runSpeed { fastSeconds += min(f.time - prev.time, 0.5) }
            if let c = course, let prev, crossedStart, finishedAt == nil,
               let t = c.finish.crossing(prev, f), t - (launchedAt ?? t) > c.minSeconds {
                finishedAt = t
            }
            // A few more seconds for the video, and so the finish line can still be moved later on.
            if let t = finishedAt, f.time - t > Self.afterFinish { return end(.finished(Pass(fixes: buffer))) }

            if f.speed < Self.stopSpeed { stoppedSince = stoppedSince ?? f.time } else { stoppedSince = nil }
            let stopped = stoppedSince.map { f.time - $0 > 2 } ?? false
            let tooLong = f.time - (launchedAt ?? f.time) > Self.maxSeconds
            guard stopped || tooLong else { return nil }
            // Already standing in the finish area.
            if finishedAt != nil { return end(.finished(Pass(fixes: buffer))) }
            let seconds = f.time - (launchedAt ?? f.time)
            // Stopping before the finish line is a spin, a red flag or a missed lane: no time.
            if course == nil, !tooLong, seconds > Self.minSeconds, fastSeconds > 5 {
                return end(.finished(Pass(fixes: buffer)))
            }
            dropped = tooLong ? .tooLong : course == nil ? .tooShort : .stopped
            return end(.abandoned)
        }
    }

    private mutating func end(_ e: Event) -> Event { reset(); return e }

    private mutating func reset() {
        state = .waiting
        buffer = []
        stoppedSince = nil
        launchedAt = nil
        startedAt = nil
        fastSeconds = 0
        clock = StartClock()
        crossedStart = false
        finishedAt = nil
    }
}

enum CourseBuilder {
    /// Guesses the lines from the first run: the start just after the launch, the
    /// finish where the car stops accelerating for good. Both can be moved by hand.
    static func guess(from pass: Pass, id: String) -> Course? {
        let f = pass.fixes
        guard f.count > 50,
              let a = f.firstIndex(where: { $0.speed >= RunDetector.launchSpeed }) else { return nil }
        var top = f.count - 1, i = f.count - 1
        while i > a {
            if f[i].speed > f[top].speed { top = i } else if f[top].speed > 8, f[i].speed < f[top].speed - 1.3 { break }
            i -= 1
        }
        guard top > a + 25 else { return nil }
        return Course(id: id, start: gate(f, a), finish: gate(f, top))
    }

    static func gate(_ f: [GPSFix], _ i: Int) -> Gate {
        Gate(lat: f[i].lat, lon: f[i].lon, heading: f[i].heading)
    }

    /// Moves a line along the driven path by `metres` (forward is positive).
    static func moved(_ g: Gate, along pass: Pass, metres: Double) -> Gate {
        let f = pass.fixes
        guard metres != 0, let near = f.indices.min(by: { g.distance(f[$0]) < g.distance(f[$1]) }) else { return g }
        var left = abs(metres), i = near
        let step = metres > 0 ? 1 : -1
        while left > 0, f.indices.contains(i + step) {
            let here = Gate(lat: f[i].lat, lon: f[i].lon, heading: 0)
            left -= here.distance(f[i + step])
            i += step
        }
        var out = gate(f, i)
        out.halfWidth = g.halfWidth
        return out
    }

    /// Start and finish times of a pass on a course.
    static func cut(_ pass: Pass, _ c: Course) -> (start: Double, finish: Double)? {
        let f = pass.fixes
        var s: Double?, clock = StartClock()
        for i in f.indices.dropFirst() {
            if s == nil { s = clock.push(f[i - 1], f[i], c.start) }
            else if let s0 = s, let t = c.finish.crossing(f[i - 1], f[i]), t - s0 > c.minSeconds { return (s0, t) }
        }
        return nil
    }
}
