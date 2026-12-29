import Foundation
import XCTest
@testable import TrackCore

func bytes(_ hex: String) -> [UInt8] {
    let c = Array(hex.filter { !$0.isWhitespace })
    return stride(from: 0, to: c.count, by: 2).map { UInt8(String(c[$0...($0 + 1)]), radix: 16)! }
}

final class GPSTests: XCTestCase {
    /// NAV-PVT example from the Dragy protocol notes (github.com/ezl0l/dragy-ble, PROTOCOL.md 5.2).
    let pvt = bytes("""
    B56201075C0040E20100EA070C120800000000000000000000000300000C505E1E2460CAE0210000000090D00300B0040000D0070000
    000000000000000000000000826C00004054890064000000400D030055000000000000000000000000000000CA23
    """)

    func testDragyFixInPieces() throws {
        XCTAssertEqual(pvt.count, 100)
        var s = UBXStream()
        XCTAssertTrue(s.push([1, 2, 0xB5]).isEmpty)
        XCTAssertTrue(s.push(Array(pvt[1..<40])).isEmpty)
        let f = try XCTUnwrap(s.push(Array(pvt[40...])).first.flatMap(GPSFix.init))
        XCTAssertEqual(f.lat, 56.838, accuracy: 1e-7)
        XCTAssertEqual(f.lon, 60.597, accuracy: 1e-7)
        XCTAssertEqual(f.speed * 3.6, 100.0008, accuracy: 1e-6)
        XCTAssertEqual(f.heading, 90, accuracy: 1e-6)
        XCTAssertEqual(f.time, 1797580800.456, accuracy: 1e-6)   // 2026-12-18T08:00:00.456Z
        XCTAssertFalse(f.good, "the example leaves gnssFixOK at 0")
    }

    func testCorruptFrameIsDroppedAndTheNextOneSurvives() {
        var bad = pvt
        bad[50] ^= 1
        var s = UBXStream()
        XCTAssertEqual(s.push(bad + pvt).count, 1)
        XCTAssertGreaterThan(s.badFrames, 0)
    }

    func fix(tow: UInt32, sec: UInt8, nano: Int32, flags: UInt8 = 1) throws -> GPSFix {
        var p = [UInt8](repeating: 0, count: 92)
        func put(_ at: Int, _ v: UInt32) { for i in 0..<4 { p[at + i] = UInt8(truncatingIfNeeded: v >> (8 * UInt32(i))) } }
        put(0, tow); p[4] = 0xEA; p[5] = 0x07; p[6] = 3; p[7] = 22; p[8] = 18; p[10] = sec
        put(16, UInt32(bitPattern: nano)); p[20] = 3; p[21] = flags; p[23] = 14
        put(24, UInt32(bitPattern: -954_000_000)); put(28, 297_000_000)
        var s = UBXStream()
        return try XCTUnwrap(GPSFix(XCTUnwrap(s.push(Dragy.frame(1, 7, p)).first)))
    }

    /// The calendar second is rounded, with a negative nanosecond part just before it turns.
    func testTimeNeverJumpsAtTheSecond() throws {
        let a = try fix(tow: 4_960, sec: 5, nano: -40_000_000), b = try fix(tow: 5_000, sec: 5, nano: 120)
        XCTAssertEqual(b.time - a.time, 0.04, accuracy: 1e-5)
        XCTAssertEqual(a.lon, -95.4, accuracy: 1e-9)
        XCTAssertTrue(a.good)
        XCTAssertFalse(try fix(tow: 5_000, sec: 5, nano: 0, flags: 0).good)
    }

    /// Every byte string here is copied from Dragy's document.
    func testDragyCommandsAndAnswers() throws {
        XCTAssertEqual(Dragy.askPerformance, bytes("B562068B1400000400000100A4400300A4400500A4400A00A4404C15"))
        XCTAssertEqual(Dragy.fourSystems, bytes(
            "B562068A2200000300001F0031100121003110010D003110000F0031100122003110012500311001E34C"))
        XCTAssertEqual(Dragy.askRate, bytes("B562068B08000000000001002130EB07"))
        XCTAssertEqual(Dragy.rate25, bytes("B562068A0A00000300000100213028001753"))
        let performance = "068B2400010400000100A44000B0710B0300A44000B0710B0500A44000B0710B0A00A44000D8B8057681"
        func reply(_ hex: String) -> Dragy.Reply? { var s = UBXStream(); return s.push(bytes("B562" + hex)).first.flatMap(Dragy.reply) }
        XCTAssertEqual(reply(performance), .performance(true))
        XCTAssertEqual(reply("068B0A000100000001002130640052C7"), .rate(10))
        XCTAssertEqual(reply("068B0A0001000000010021302800164F"), .rate(25))
        var s = UBXStream()
        XCTAssertEqual(s.push(Dragy.frame(6, 0x8B, [1, 4, 0, 0, 1, 0, 0xA4, 0x40, 0, 0, 0, 0])).first.flatMap(Dragy.reply), .performance(false))
    }

    func testClockSyncIgnoresLatePackets() throws {
        var c = ClockSync()
        for i in 0..<100 { c.fix(gpsTime: Double(i) * 0.04, arrival: 1000 + Double(i) * 0.04 + 0.03 + (i % 7 == 0 ? 0.2 : 0)) }
        XCTAssertEqual(try XCTUnwrap(c.gpsTime(arrival: 1002.03)), 2, accuracy: 1e-6)
    }
}

final class CarTests: XCTestCase {
    func testPackets() throws {
        let a = try XCTUnwrap(CarPacket(notification: bytes("0100FFFF 1194 0E10 FF 32 28 04")))
        XCTAssertEqual(a.values[.speed], 45)
        XCTAssertEqual(a.values[.rpm], 3600)
        XCTAssertEqual(a.values[.throttle], 100)
        XCTAssertEqual(a.values[.lock], 40)
        let b = try XCTUnwrap(CarPacket(notification: bytes("0200FFFF FB2E 00B4 7FFF 02 01")))
        XCTAssertEqual(b.values[.steer], -123.4)
        XCTAssertEqual(b.values[.brake], 18)
        XCTAssertNil(b.values[.clutchTemp])
        XCTAssertEqual(b.values[.abs], 1)
        let c = try XCTUnwrap(CarPacket(notification: bytes("0500FFFF 0138 FD94 0000 00 03")))
        XCTAssertEqual(c.values[.torque], 312)
        XCTAssertEqual(try XCTUnwrap(c.values[.boost]), -0.62, accuracy: 1e-9)
        XCTAssertTrue(try XCTUnwrap(CarPacket(notification: bytes("0500FFFF 0000 0000 0000 00 01"))).values.isEmpty)
        XCTAssertNil(CarPacket(notification: bytes("2301 0000 0000 0000 0000 0000")))
    }
    func testAllowCommandMatchesTheBoard() {
        XCTAssertEqual(CarPacket.allow(0xFFFF0003, everyMs: 50), bytes("02 0032 FFFF0003"))
    }
}

final class CameraTests: XCTestCase {
    /// First line of DJI's own test vectors, test/connect_cmd_frame_builder/connect_cmd_frame.txt.
    func testConnectMatchesDJI() {
        let f = DJIRemote.connect(deviceId: 0x12345678, mac: bytes("38 34 56 78 9A BC"), code: 0x1FFE, seq: 1)
        XCTAssertEqual(DJIRemote.encode(f), bytes(
            "AA330002000000000100982F00197856341206383456789ABC00000000000000000000000000000000FE1F00000000796C667C"))
    }
    /// The worked example in DJI's docs/protocol_data_segment.md (mode switch).
    func testDecodesDJIsExample() throws {
        let raw = bytes("AA1B0001000000000500 57EE 1D04 000033FF 0A 01473936 F4FAE1D0")
        let f = try XCTUnwrap(DJIRemote.decode(raw))
        XCTAssertEqual(f, DJIRemote.Frame(set: 0x1D, id: 4, type: 1, seq: 5, payload: bytes("000033FF 0A 01473936")))
        XCTAssertEqual(DJIRemote.encode(f), raw)
        for i in raw.indices { var bad = raw; bad[i] ^= 0x10; XCTAssertNil(DJIRemote.decode(bad), "byte \(i)") }
    }
    func testVerdictAndStatus() {
        var p = [UInt8](repeating: 0, count: 33)
        p[26] = 2
        XCTAssertEqual(DJIRemote.verdict(.init(set: 0, id: 0x19, type: 2, seq: 9, payload: p)), .approved)
        p[27] = 1
        XCTAssertEqual(DJIRemote.verdict(.init(set: 0, id: 0x19, type: 2, seq: 9, payload: p)), .rejected)
        var s = [UInt8](repeating: 0, count: 38)
        s[0] = 1; s[1] = 3; s[15] = 0x10; s[16] = 0x27; s[37] = 77
        XCTAssertEqual(DJIRemote.status(.init(set: 0x1D, id: 2, type: 0, seq: 1, payload: s)),
                       .init(recording: true, battery: 77, freeMB: 10000, remainSeconds: 0, tooHot: false, asleep: false))
        var m = [UInt8](repeating: 0, count: 46)
        m[0] = 1; m[1] = 5; m.replaceSubrange(2..<7, with: Array("VIDEO".utf8)); m[23] = 2; m[24] = 4
        m.replaceSubrange(25..<29, with: Array("4K60".utf8))
        XCTAssertEqual(DJIRemote.modeText(.init(set: 0x1D, id: 6, type: 0, seq: 1, payload: m)), "VIDEO 4K60")
    }
    func testRecordIsDJIsPayload() {
        XCTAssertEqual(DJIRemote.record(true, seq: 1).payload, bytes("0000FF33 00 00000000"))
        XCTAssertEqual(DJIRemote.record(false, seq: 1).payload[4], 1)
    }
}

final class RunTests: XCTestCase {
    func run(_ d: inout RunDetector, _ f: [GPSFix]) -> [RunDetector.Event] { f.compactMap { d.push($0) } }

    func testFirstRunSetsTheLinesAndTheSecondIsTimedByThem() throws {
        var d = RunDetector()
        let one = run(&d, SampleDrive.fixes(from: 1000))
        guard one.count == 2, one[0] == .launched, case .finished(let p) = one[1] else { return XCTFail("\(one)") }
        let c = try XCTUnwrap(CourseBuilder.guess(from: p, id: "a"))
        let t1 = try XCTUnwrap(CourseBuilder.cut(p, c))
        XCTAssertTrue((25...60).contains(t1.finish - t1.start), "\(t1)")

        d.course = c
        let f2 = SampleDrive.fixes(from: 2000, sideways: 1.5)
        XCTAssertTrue(d.staged(f2[0]))
        var done: Pass?, at = 0.0
        for f in f2 { if case .finished(let p)? = d.push(f) { done = p; at = f.time } }
        let t2 = try XCTUnwrap(CourseBuilder.cut(try XCTUnwrap(done), c))
        XCTAssertEqual(t2.finish - t2.start, t1.finish - t1.start, accuracy: 0.1)
        XCTAssertLessThan(at - t2.finish, 3.2, "reported right after the line, not when the car stops")
    }

    /// The three runs behind "Show an example"; TRACK_OUT gets them for the coach (see CoreTests/coach.test.mjs).
    func testExampleRuns() throws {
        var d = RunDetector(), runs: [[String: Any]] = []
        for (i, slow) in SampleDrive.exampleSlow.enumerated() {
            for f in SampleDrive.fixes(from: 1_800_000_000 + Double(i) * 600, slow: slow) {
                guard case .finished(let p)? = d.push(f) else { continue }
                if d.course == nil { d.course = CourseBuilder.guess(from: p, id: "example") }
                let cut = try XCTUnwrap(CourseBuilder.cut(p, try XCTUnwrap(d.course)))
                runs.append(SavedRun(id: "r\(i)", day: "", courseId: "example", fixes: p.fixes, car: [:], start: cut.start, finish: cut.finish).coachRun())
            }
        }
        XCTAssertEqual(runs.count, 3)
        XCTAssertEqual(Set(runs.compactMap { $0["time"] as? Double }).count, 3)
        if let out = ProcessInfo.processInfo.environment["TRACK_OUT"] {
            try JSONSerialization.data(withJSONObject: runs).write(to: URL(fileURLWithPath: "\(out)/example.json"))
        }
    }

    func testPaddockAndSlowDrivingAreNotRuns() {
        var d = RunDetector()
        XCTAssertEqual(run(&d, SampleDrive.fixes(from: 0, top: 5)), [])
        XCTAssertEqual(run(&d, SampleDrive.fixes(from: 1000, top: 9)), [.launched, .abandoned])
        d.course = Course(id: "far", start: Gate(lat: 29.9, lon: -95.4, heading: 0), finish: Gate(lat: 29.9, lon: -95.5, heading: 0))
        XCTAssertEqual(run(&d, SampleDrive.fixes(from: 2000)), [], "with a course set, only its start line starts a run")
    }

    func testStoppingBeforeTheFinishIsNotATime() throws {
        var d = RunDetector()
        guard case .finished(let p)? = run(&d, SampleDrive.fixes(from: 0)).last else { return XCTFail() }
        d.course = CourseBuilder.guess(from: p, id: "a")
        let spun = SampleDrive.fixes(from: 500).filter { $0.time < 525 }
        let still = (1...100).map { i -> GPSFix in var f = spun.last!; f.time += Double(i) * 0.04; f.speed = 0; return f }
        XCTAssertEqual(run(&d, spun + still), [.launched, .abandoned])
    }

    func testMovingALineChangesTheTimeByThatDistance() throws {
        var d = RunDetector()
        guard case .finished(let p)? = run(&d, SampleDrive.fixes(from: 0)).last else { return XCTFail() }
        var c = try XCTUnwrap(CourseBuilder.guess(from: p, id: "a"))
        let before = try XCTUnwrap(CourseBuilder.cut(p, c))
        c.start = CourseBuilder.moved(c.start, along: p, metres: 10)
        let after = try XCTUnwrap(CourseBuilder.cut(p, c))
        XCTAssertEqual(after.start - before.start, 10 / 9.0, accuracy: 0.45)
        XCTAssertEqual(after.finish, before.finish)
    }

    func testCoachRunKeepsLiveChannelsAndDropsDeadOnes() throws {
        // 1000.01, so no fix falls exactly on the window edges below.
        let f = SampleDrive.fixes(from: 1000.01, top: 14)
        let t = stride(from: 1000.0, to: 1058, by: 0.06).map { $0 }
        var r = SavedRun(id: "r1", day: "d", courseId: "a", fixes: f, car: [:], start: 1004, finish: 1048)
        r.car["throttle"] = .init(t: t, v: t.map { $0.truncatingRemainder(dividingBy: 10) * 10 })
        r.car["steer"] = .init(t: t, v: t.map { _ in 0 })
        r.car["abs"] = .init(t: t, v: t.map { _ in 0 })
        r.car["brake"] = .init(t: Array(t.prefix(200)), v: t.prefix(200).map { $0 })
        let c = r.coachRun(), ch = try XCTUnwrap(c["ch"] as? [String: [Double]])
        XCTAssertEqual(Set(ch.keys), ["lat", "lon", "v", "ax", "ay", "thr", "abs"])
        XCTAssertEqual(ch["v"]?.count, 881)
        XCTAssertEqual(c["rate"] as? Double, 25)
        XCTAssertEqual((c["gaps"] as? [[Int]])?.count, 0)
        r.fixes.removeAll { $0.time > 1020 && $0.time < 1022 }
        XCTAssertEqual(r.coachRun()["gaps"] as? [[Int]], [[319, 361]])
    }
}

/// Replays real RaceChrono exports if TRACK_CSV_DIR points at a folder of them, and
/// compares this code's times with RaceChrono's. Nobody's GPS tracks live in this repo.
final class RealRunTests: XCTestCase {
    func load(_ url: URL) throws -> (fixes: [GPSFix], lap: ClosedRange<Double>, csv: String)? {
        let csv = try String(contentsOf: url, encoding: .utf8)
        let lines = csv.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        guard let h = lines.firstIndex(where: { $0.first == "timestamp" }) else { return nil }
        let names = lines[h], src = lines[h + 2]
        func col(_ n: String) -> Int? { names.indices.first { names[$0] == n && src[$0].contains("gps") } }
        guard let la = col("latitude"), let lo = col("longitude"), let sp = col("speed"), let be = col("bearing"),
              let lap = names.firstIndex(of: "lap_number") else { return nil }
        var fixes: [GPSFix] = [], inLap: [Double] = []
        for r in lines[(h + 3)...] where r.count == names.count {
            guard let t = Double(r[0]), let a = Double(r[la]), let o = Double(r[lo]), let v = Double(r[sp]), let b = Double(r[be]) else { continue }
            if let l = fixes.last, l.lat == a, l.lon == o, v > 1 { continue }   // RaceChrono's in-between rows
            fixes.append(GPSFix(time: t, lat: a, lon: o, speed: v, heading: b, hAcc: 0.2, sats: 20, good: true))
            if !r[lap].isEmpty { inLap.append(t) }
        }
        guard let a = inLap.first, let b = inLap.last else { return nil }
        return (fixes, a...b, csv)
    }

    func testAgainstRaceChrono() throws {
        guard let dir = ProcessInfo.processInfo.environment["TRACK_CSV_DIR"] else { throw XCTSkip("TRACK_CSV_DIR not set") }
        let out = ProcessInfo.processInfo.environment["TRACK_OUT"]
        let prefix = ProcessInfo.processInfo.environment["TRACK_PREFIX"] ?? ""
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "csv" && $0.lastPathComponent.hasPrefix(prefix) }.sorted { $0.path < $1.path }
        XCTAssertFalse(files.isEmpty)
        var course: Course?, auto: Course?, runs: [[String: Any]] = []
        for u in files {
            guard let (f, lap, _) = try load(u) else { continue }
            var d = RunDetector()
            var ev = f.compactMap { d.push($0) }
            // These exports end while the car is still rolling after the finish. Bring it to a stop.
            var tail = f.last!
            for _ in 0..<150 where ev.count < 2 { tail.time += 0.04; tail.speed = max(0, tail.speed - 0.3); if let e = d.push(tail) { ev.append(e) } }
            // RaceChrono's own lines, taken from the first file, applied to every file.
            if course == nil {
                func g(_ t: Double) -> Gate { let i = f.firstIndex { $0.time >= t - 1e-6 }!; return CourseBuilder.gate(f, i) }
                course = Course(id: "rc", start: g(lap.lowerBound), finish: g(lap.upperBound))
            }
            let mine = CourseBuilder.cut(Pass(fixes: f), course!)
            var line = "\(u.lastPathComponent) fixes=\(f.count) RaceChrono=\(String(format: "%.3f", lap.upperBound - lap.lowerBound))"
            line += " sameLines=\(mine.map { String(format: "%.3f", $0.finish - $0.start) } ?? "-") events=\(ev.map { e -> String in if case .finished = e { return "finished" }; return "\(e)" })"
            if case .finished(let p)? = ev.last {
                if auto == nil { auto = CourseBuilder.guess(from: p, id: "auto") }
                if let a = auto, let c = CourseBuilder.cut(p, a) { line += String(format: " autoLines=%.3f", c.finish - c.start) }
            }
            var timed = RunDetector(course: auto)
            line += " withLines=" + f.compactMap { x -> String? in timed.push(x).map { e in if case .finished = e { return "finished" }; return "\(e)" } }.joined(separator: ",")
            print(line)
            if let m = mine {
                let r = SavedRun(id: "r\(Int(m.start * 1000))", day: "", courseId: "rc", fixes: f, car: [:], start: m.start, finish: m.finish)
                runs.append(r.coachRun())
                if let out { try r.raceChronoCSV().write(toFile: "\(out)/\(u.lastPathComponent)", atomically: true, encoding: .utf8) }
            }
        }
        if let out { try JSONSerialization.data(withJSONObject: runs).write(to: URL(fileURLWithPath: "\(out)/runs.json")) }
    }
}
