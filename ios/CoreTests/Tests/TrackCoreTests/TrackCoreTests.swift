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
        XCTAssertEqual(b.values[.eds], 0)
        let d = try XCTUnwrap(CarPacket(notification: bytes("0200FFFF 0000 0000 7FFF 00 0C"))).values
        XCTAssertEqual([d[.abs], d[.esp], d[.eds], d[.reverse]], [0, 0, 1, 1])
        let e = try XCTUnwrap(CarPacket(notification: bytes("0400FFFF 82 87 41 00 1E 23 FFEC"))).values
        XCTAssertEqual([e[.coolant], e[.oil], e[.intake], e[.gearboxTemp], e[.oilPressure], e[.gearboxTorque]], [90, 95, 25, nil, 3.5, -20])
        let k = try XCTUnwrap(CarPacket(notification: bytes("0600FFFF FE3E 00 F6 7F E2 E2 01"))), kv = k.values
        XCTAssertEqual([kv[.timing], kv[.knock1], kv[.knock2], kv[.knock3], kv[.knock4], kv[.knock]], [-4.5, 0, -1, nil, -3, -3])
        XCTAssertEqual(k.data, bytes("FE3E 00 F6 7F E2 E2 01"))
        let c = try XCTUnwrap(CarPacket(notification: bytes("0500FFFF 0138 FD94 0258 00 83")))
        XCTAssertEqual(c.values[.manifold], 600)
        XCTAssertEqual(c.values[.selector], 8)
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
        // From a real Action 6 in photo mode, and in video mode while recording.
        func real(_ hex: String) -> DJIRemote.Status? { DJIRemote.status(.init(set: 0x1D, id: 2, type: 0, seq: 1, payload: bytes(hex))) }
        let photo = real("050103010000000001000000000000728b0000fe260000000000000000000000000000000060")
        XCTAssertEqual(photo?.cantFilm, true)
        XCTAssertEqual(photo?.recording, false)
        let film = real("01030a070001000001000000000000718b0000000000001f1100000000000000000000000060")
        XCTAssertEqual(film?.cantFilm, false)
        XCTAssertEqual(film?.recording, true)
        XCTAssertEqual(film?.battery, 96)
        var m = [UInt8](repeating: 0, count: 46)
        m[0] = 1; m[1] = 5; m.replaceSubrange(2..<7, with: Array("VIDEO".utf8)); m[23] = 2; m[24] = 4
        m.replaceSubrange(25..<29, with: Array("4K60".utf8))
        XCTAssertEqual(DJIRemote.modeText(.init(set: 0x1D, id: 6, type: 0, seq: 1, payload: m)), "VIDEO 4K60")
    }
    func testRecordIsDJIsPayload() {
        let z = DJIRemote.sleep(seq: 7)
        XCTAssertEqual([z.set, z.id] + z.payload, [0, 0x1A, 3])
        XCTAssertEqual(DJIRemote.record(true, seq: 1).payload, bytes("0000FF33 00 00000000"))
        XCTAssertEqual(DJIRemote.record(false, seq: 1).payload[4], 1)
        // DJI's example with video in place of hyperlapse.
        let v = DJIRemote.videoMode(seq: 5)
        XCTAssertEqual([v.set, v.id] + v.payload, bytes("1D 04 000033FF 01 01473936"))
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

final class RunTableTests: XCTestCase {
    private func sample() -> SavedRun {
        let t = stride(from: 1_800_000_000.0, to: 1_800_000_058, by: 0.06).map { $0 }
        var r = SavedRun(id: "r1800000004012", day: "2027-01-15", courseId: "a", fixes: SampleDrive.fixes(from: 1_800_000_000, top: 14), car: [:],
                         start: 1_800_000_004.0123, finish: 1_800_000_048.3456, cones: 2, gpsName: "DRG70, x")
        for c in CarChannel.allCases { r.car[c.rawValue] = .init(t: t, v: t.map { sin($0 - 1_800_000_000) * 10 + 20 }) }
        r.car["gear"] = .init(t: t, v: t.map { $0 < 1_800_000_020 ? 2 : 3 })
        r.car["brake"] = .init(t: t.filter { $0 < 1_800_000_030 }, v: t.filter { $0 < 1_800_000_030 }.map { _ in 7.5 })
        return r
    }
    private func cells(_ s: String) -> [[String]] { s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) } }

    func testEveryChannelAndTheExactTime() throws {
        let r = sample(), csv = r.raceChronoCSV(), rows = cells(csv), names = rows[4]
        XCTAssertEqual(names.count, 5 + 6 + CarChannel.allCases.count)
        XCTAssertEqual(Set(names).count, names.count)
        let body = rows[7...].filter { $0.count > 1 }
        XCTAssert(body.allSatisfy { $0.count == names.count } && rows[5].count == names.count && rows[6].count == names.count)
        let lap = body.filter { $0[2] == "1" }, e = lap.compactMap { Double($0[3]) }
        XCTAssertEqual(e.first, 0)
        XCTAssertEqual(try XCTUnwrap(e.last), r.time, accuracy: 0.0006)
        XCTAssert(zip(e, e.dropFirst()).allSatisfy { $0 < $1 })
        XCTAssertEqual(e.count, Int(r.time * 25) + 2)
        XCTAssertEqual(body.first?[2], "")
        XCTAssertEqual(body.last?[2], "")
        func at(_ name: String, _ sec: Double) throws -> String { let i = try XCTUnwrap(names.firstIndex(of: name)); return try XCTUnwrap(lap.first { Double($0[3])! >= sec })[i] }
        XCTAssertEqual(try at("gear", 15.9), "2")
        XCTAssertEqual(try at("gear", 16.1), "3")
        XCTAssertEqual(try at("brake_pressure", 20), "7.5")
        XCTAssertEqual(try at("brake_pressure", 30), "")
        if let out = ProcessInfo.processInfo.environment["TRACK_OUT"] { try csv.write(toFile: "\(out)/table.csv", atomically: true, encoding: .utf8) }
    }
    func testAHoleInTheGPSStaysEmpty() throws {
        var r = sample()
        r.fixes.removeAll { $0.time > 1_800_000_020 && $0.time < 1_800_000_022 }
        let rows = cells(r.raceChronoCSV())
        XCTAssertEqual(rows[7...].filter { $0.count > 5 && $0[5].isEmpty }.count, 50, accuracy: 2)
    }
    func testOneLinePerRun() {
        let r = sample(), row = RunTable.row(r, zone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(row.count, RunTable.header.count)
        XCTAssertEqual(Array(row[0...7]), ["r1800000004012.csv", "2027-01-15", "08:00:04", "a", "44.333", "2", "48.333", "no"])
        XCTAssertEqual(row[20], "DRG70  x")
        XCTAssert(row.allSatisfy { !$0.contains(",") })
        var later = r
        later.id = "r1800000604012"
        var t = RunTable.updated("", row: RunTable.row(later))
        t = RunTable.updated(t, row: row)
        t = RunTable.updated(t, row: row)
        XCTAssertEqual(t.split(separator: "\n").map { $0.prefix(14) }, ["file,date,star", "r1800000004012", "r1800000604012"])
        t = RunTable.updated(t, gone: r.id)
        XCTAssertEqual(t.split(separator: "\n").count, 2)
        if let out = ProcessInfo.processInfo.environment["TRACK_OUT"] { try? t.write(toFile: "\(out)/runs.csv", atomically: true, encoding: .utf8) }
    }
}

/// What the live page says, checked by replaying drives.
final class LiveRunTests: XCTestCase {
    private func course(_ id: String = "a") throws -> (Course, SavedRun) {
        var d = RunDetector(), p: Pass?
        for f in SampleDrive.fixes(from: 1000, slow: [(150...300, 0.72)]) { if case .finished(let q)? = d.push(f) { p = q } }
        let pass = try XCTUnwrap(p), c = try XCTUnwrap(CourseBuilder.guess(from: pass, id: id)), cut = try XCTUnwrap(CourseBuilder.cut(pass, c))
        return (c, SavedRun(id: "r1", day: "", courseId: id, fixes: pass.fixes, car: [:], start: cut.start, finish: cut.finish))
    }
    /// Phases in order without repeats; distances don't count as different.
    private func replay(_ f: [GPSFix], _ c: Course?, best: SavedRun? = nil, each: (LiveRun) -> Void = { _ in }) -> (phases: [LiveRun.Phase], live: LiveRun) {
        var d = RunDetector(course: c), live = LiveRun(), out: [LiveRun.Phase] = []
        live.against(best)
        for x in f {
            let e = d.push(x)
            live.push(x, d, e)
            each(live)
            var p = live.phase
            if case .toStart = p { p = .toStart(0) }
            if out.last != p { out.append(p) }
        }
        return (out, live)
    }

    func testFromTheStartLineToTheTime() throws {
        let (c, best) = try course()
        var gaps: [Double] = [], clock = 0.0
        let r = replay(SampleDrive.fixes(from: 5000), c, best: best) { l in
            if l.phase == .running { XCTAssertGreaterThanOrEqual(l.time, clock); clock = l.time; if let g = l.gap { gaps.append(g) } }
        }
        XCTAssertEqual(r.phases, [.ready, .running, .finished])
        let cut = try XCTUnwrap(CourseBuilder.cut(Pass(fixes: SampleDrive.fixes(from: 5000)), c))
        XCTAssertEqual(r.live.time, cut.finish - cut.start, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(r.live.gap), cut.finish - cut.start - best.time, accuracy: 0.001)
        // Level up to the slow part of the best run, then ahead, and no jump at the line.
        XCTAssertEqual(gaps[100], 0, accuracy: 0.1)
        XCTAssertLessThan(try XCTUnwrap(gaps.last), -0.5)
        XCTAssertEqual(try XCTUnwrap(gaps.last), try XCTUnwrap(r.live.gap), accuracy: 0.1)
        XCTAssert(zip(gaps, gaps.dropFirst()).allSatisfy { abs($1 - $0) < 0.15 })
    }
    func testTheSameRunHasNoGap() throws {
        let (c, best) = try course()
        var most = 0.0
        _ = replay(best.fixes, c, best: best) { l in if l.phase == .running { most = max(most, abs(l.gap ?? 0)) } }
        XCTAssertLessThan(most, 0.06)
    }
    func testTheFirstRunWithoutACourse() {
        XCTAssertEqual(replay(SampleDrive.fixes(from: 0), nil).phases, [.firstRun, .running, .finished])
        XCTAssertEqual(replay(SampleDrive.fixes(from: 0, top: 9), nil).phases, [.firstRun, .running, .dropped(.tooShort)])
    }
    func testWhyARunGotNoTime() throws {
        let (c, _) = try course()
        let spun = SampleDrive.fixes(from: 500).filter { $0.time < 525 }
        func after(_ n: Int, _ change: (inout GPSFix, Double) -> Void) -> [GPSFix] { (1...n).map { i in var f = spun.last!; f.time += Double(i) * 0.04; f.speed = 0; change(&f, Double(i) * 0.04); return f } }
        XCTAssertEqual(replay(spun + after(100) { _, _ in }, c).phases, [.ready, .running, .dropped(.stopped)])
        XCTAssertEqual(replay(spun + after(1) { f, _ in f.time += 30 }, c).phases.last, .dropped(.noGPS))
        XCTAssertEqual(replay(spun + after(6000) { f, _ in f.speed = 5 }, c).phases.last, .dropped(.tooLong))
        // A minute later the page is back to showing the way to the start.
        XCTAssertEqual(replay(spun + after(2000) { _, _ in }, c).phases.last, .toStart(0))
    }
    func testWhyNoRunStarted() throws {
        let (c, _) = try course()
        // Along the line's own direction, `from` to `to` metres past it.
        func drive(_ from: Double, _ to: Double, speed: Double, across: Double = 0) -> [GPSFix] {
            let n = Int(abs(to - from) / speed / 0.04), h = c.start.heading * .pi / 180, r = 6371000 * Double.pi / 180
            return (0...n).map { i in
                let a = from + (to - from) * Double(i) / Double(n)
                return GPSFix(time: 100 + Double(i) * 0.04, lat: c.start.lat + (a * cos(h) - across * sin(h)) / r,
                              lon: c.start.lon + (a * sin(h) + across * cos(h)) / (r * cos(c.start.lat * .pi / 180)), speed: speed, heading: 0, hAcc: 0.2, sats: 20, good: true)
            }
        }
        let back = replay(drive(50, -20, speed: 8), c)
        XCTAssertEqual(back.phases, [.toStart(0), .pastStart, .ready])
        XCTAssertEqual(back.live.miss, .wrongWay)
        XCTAssertEqual(replay(drive(-20, 12, speed: 1.5), c).live.miss, .tooSlow)
        XCTAssertEqual(replay(drive(-20, 10, speed: 8, across: 18), c).live.miss, .beside)
        XCTAssertEqual(replay(drive(-20, 10, speed: 8), c).phases, [.ready, .running])
        XCTAssertNil(replay(drive(-60, -40, speed: 8), c).live.miss)
    }
    /// Jan 1, 2027: the car waited on the line, rolled off slowly and nothing was recorded.
    func testWaitingOnTheLineStartsWhenTheCarSetsOff() throws {
        let (c, _) = try course(), h = c.start.heading * .pi / 180, r = 6371000 * Double.pi / 180
        for past in [-0.3, 0.2, 2, 4] {
            var fixes: [GPSFix] = [], a = past, t = 100.0, v = 0.0
            while a < 150 {
                // 10 s of standing, with a position that wanders by 0.5 m.
                let wander = v == 0 ? 0.5 * sin(t * 1.3) : 0
                fixes.append(GPSFix(time: t, lat: c.start.lat + (a + wander) * cos(h) / r, lon: c.start.lon + (a + wander) * sin(h) / (r * cos(c.start.lat * .pi / 180)),
                                    speed: v, heading: c.start.heading, hAcc: 0.3, sats: 20, good: true))
                t += 0.04
                if t > 110 { v = min(3.5, v + 0.6 * 0.04) }
                a += v * 0.04
            }
            var d = RunDetector(course: c), began: Double?
            for f in fixes { if d.push(f) == .launched { began = d.startedAt } }
            XCTAssertEqual(try XCTUnwrap(began, "\(past)"), 110, accuracy: 1.6, "\(past)")
        }
    }
    func testEventsReachTheSessionButRawMessagesDoNot() {
        final class Box: @unchecked Sendable { var got: [String] = [] }
        let log = LinkLog(), box = Box()
        log.forward { _, text in box.got.append(text) }
        log.add("run", "ready")
        log.message("remote", set: 1, id: 2, [1, 2])
        log.forward(nil)
        log.add("run", "later")
        XCTAssertEqual(box.got, ["run: ready"])
        XCTAssertTrue(log.text.contains("<- 01/02 0102") && log.text.contains("later"))
    }
    func testNoPositionIsSaid() throws {
        let (c, _) = try course()
        var f = SampleDrive.fixes(from: 0)[0]
        f.good = false; f.sats = 3
        XCTAssertEqual(replay([f], c).phases, [.noGPS(3)])
        var l = replay([SampleDrive.fixes(from: 0)[0]], c).live
        XCTAssertEqual(l.phase, .ready)
        l.silent()
        XCTAssertEqual(l.phase, .noGPS(nil))
    }
    /// In an empty lot the finish can come after 8 s.
    func testAShortWalkedCourseGetsATime() throws {
        var (c, _) = try course()
        let path = (0...150).map { Double($0) / 111_195 }
        c.walk = WalkedPath(lat: path.map { 29.7 + $0 }, lon: path.map { _ in -95.4 }, accuracy: 0.2)
        XCTAssertEqual(c.minSeconds, 7.5, accuracy: 0.1)
        // 11 s after the start.
        let f = SampleDrive.fixes(from: 0)
        let i = try XCTUnwrap(f.firstIndex { c.start.position($0).along >= 0 && $0.speed > 3 })
        c.finish = CourseBuilder.gate(f, try XCTUnwrap(f.firstIndex { $0.time > f[i].time + 11 }))
        XCTAssertEqual(Array(replay(f, c).phases.prefix(3)), [.ready, .running, .finished])
    }
    func testTheMapHoldsTheCourseAndTheCar() throws {
        let (c, best) = try course(), m = try XCTUnwrap(LiveMap(c, run: best))
        XCTAssertGreaterThan(m.line.count, 100)
        XCTAssertEqual(hypot(m.start[0].x - m.start[1].x, m.start[0].y - m.start[1].y), 16, accuracy: 0.01)
        let b = m.box(nil), far = m.box(OverlayPoint(b.x1 + 2000, 0)), near = m.box(OverlayPoint(b.x1 + 50, 0))
        XCTAssert(m.line.allSatisfy { $0.x >= b.x0 && $0.x <= b.x1 && $0.y >= b.y0 && $0.y <= b.y1 })
        XCTAssertEqual(far, b)
        XCTAssertGreaterThan(near.x1, b.x1)
    }
}

final class WalkTests: XCTestCase {
    /// Walks a driven path at 1.4 m/s with the receiver wandering by about half a metre.
    static func walk(_ drive: [GPSFix], from t0: Double, cones: [Int] = [], off: Double = 0) -> (path: WalkedPath, walk: CourseWalk)? {
        var w = CourseWalk(), t = t0
        let deg = 6371000 * Double.pi / 180
        func add(_ f: GPSFix, _ n: Int) {
            for _ in 0..<n {
                var g = f
                g.time = t
                g.lat += (off + 0.5 * sin(t / 7)) / deg
                g.lon += 0.5 * cos(t / 5) / deg
                g.speed = 1.4
                g.hAcc = 1
                w.push(g)
                t += 0.04
            }
        }
        add(drive[0], 200)
        guard w.setStart() else { return nil }
        var left = 0.0
        for i in drive.indices.dropFirst() {
            left += CourseWalk.metres(drive[i - 1].lat, drive[i - 1].lon, drive[i].lat, drive[i].lon).far
            while left > 0.056 { add(drive[i], 1); left -= 0.056 }
            if cones.contains(i) {
                add(drive[i], 50)
                guard w.addMark() else { return nil }
            }
        }
        add(drive.last!, 50)
        return w.path().map { ($0, w) }
    }
    /// Leaves the line at `at`, goes to each of `by` (metres ahead, to the right) and back onto the line at `on`.
    private struct Detour { var at: Int, by: [(Double, Double)], on: Int }
    /// The line someone means to walk, 1 m a point, with detours put in.
    private func detoured(_ line: [(Double, Double)], _ detours: [Detour]) -> (x: [Double], y: [Double]) {
        var out: [(Double, Double)] = []
        for (i, p) in line.enumerated() where !detours.contains(where: { i > $0.at && i < $0.on }) {
            out.append(p)
            guard let d = detours.first(where: { $0.at == i }) else { continue }
            let n = line[i + 1], h = (n.0 - p.0, n.1 - p.1)
            let stops = d.by.map { (p.0 + $0.0 * h.0 + $0.1 * h.1, p.1 + $0.0 * h.1 - $0.1 * h.0) } + [line[d.on]]
            for q in stops {
                let from = out.last!, m = hypot(q.0 - from.0, q.1 - from.1), steps = max(1, Int(m.rounded()))
                for s in 1...steps { out.append((from.0 + (q.0 - from.0) * Double(s) / Double(steps), from.1 + (q.1 - from.1) * Double(s) / Double(steps))) }
            }
        }
        return (out.map(\.0), out.map(\.1))
    }
    private func length(_ x: [Double], _ y: [Double]) -> Double { x.indices.dropFirst().reduce(0) { $0 + hypot(x[$1] - x[$1 - 1], y[$1] - y[$1 - 1]) } }

    func testDetoursAreNotPartOfTheCourse() {
        // 60 m straight, a left-hander of 15 m radius, 60 m straight.
        var line = (0...60).map { (0.0, Double($0)) }
        for i in 1...23 { let a = Double(i) / 15; line.append((-15 + 15 * cos(a), 60 + 15 * sin(a))) }
        for i in 1...60 { line.append((line[83].0 - Double(i) * sin(23.0 / 15), line[83].1 + Double(i) * cos(23.0 / 15))) }
        let cases: [(String, [Detour])] = [
            ("nothing", []),
            ("to a cone and back", [Detour(at: 30, by: [(0, 8)], on: 31)]),
            ("along a wall, back to a cone on the other side", [Detour(at: 20, by: [(2, -4), (20, -4), (6, 4)], on: 42)]),
            ("several", [Detour(at: 20, by: [(1, 6)], on: 21), Detour(at: 45, by: [(0, -10)], on: 46), Detour(at: 100, by: [(2, 7)], on: 101)]),
            ("right at the start", [Detour(at: 1, by: [(0, 8)], on: 2)]),
            ("in the corner", [Detour(at: 70, by: [(0, 9)], on: 71)]),
        ]
        for (name, detours) in cases {
            let w = detoured(line, detours)
            let k = WalkLine.keep(w.x, w.y)
            let x = WalkLine.rounded(k.points.map { w.x[$0] }, cuts: k.cuts), y = WalkLine.rounded(k.points.map { w.y[$0] }, cuts: k.cuts)
            XCTAssertEqual(length(x, y), length(line.map(\.0), line.map(\.1)), accuracy: 6, name)
            let off = zip(x, y).map { p in line.map { hypot($0.0 - p.0, $0.1 - p.1) }.min()! }.max()!
            XCTAssertLessThan(off, name.hasPrefix("along a wall") ? 5 : 2.5, name)
            // Never back: every step goes the way of the course.
            for i in x.indices.dropFirst(4) where i + 4 < x.count {
                let a = atan2(y[i] - y[i - 4], x[i] - x[i - 4]), b = atan2(y[i + 4] - y[i], x[i + 4] - x[i])
                XCTAssertLessThan(abs((a - b).remainder(dividingBy: 2 * .pi)) * 180 / .pi, 100, "\(name) at \(i)")
            }
            XCTAssertEqual(k.cuts.isEmpty, detours.isEmpty, name)
            print(String(format: "line %.0f m, off by %.1f, %d cuts: ", length(x, y), off, k.cuts.count) + name)
        }
    }
    func testLeftAndRightCones() throws {
        let f = SampleDrive.fixes(from: 0), deg = 6371000 * Double.pi / 180
        var d = RunDetector(), p: Pass?
        for x in f { if case .finished(let q)? = d.push(x) { p = q } }
        let pass = try XCTUnwrap(p), c = try XCTUnwrap(CourseBuilder.guess(from: pass, id: "a")), cut = try XCTUnwrap(CourseBuilder.cut(pass, c))
        let run = SavedRun(id: "r", day: "", courseId: "a", fixes: pass.fixes, car: [:], start: cut.start, finish: cut.finish)
        // 2 m beside the car's line, and right under it.
        func mark(_ sec: Double, right: Double, _ k: ConeSide?) throws -> CourseMark {
            let g = try XCTUnwrap(pass.fixes.first { $0.time > cut.start + sec }), h = g.heading * .pi / 180
            return CourseMark(lat: g.lat - right * sin(h) / deg, lon: g.lon + right * cos(h) / (deg * cos(g.lat * .pi / 180)), at: sec, recorded: k)
        }
        let marks = [try mark(5, right: 2, .right), try mark(8, right: 2, .left), try mark(12, right: 0, .left), try mark(15, right: 0, nil), try mark(18, right: -2, nil)]
        let w = WalkedPath(lat: [], lon: [], marks: marks, accuracy: 0.2)
        let passes = SavedRun.conePasses(w, run: run, runs: [run])
        XCTAssertEqual(passes.map(\.side), [.right, .left, .left, nil, .left])
        XCTAssertEqual(passes.map(\.wrong), [false, true, false, false, false])

        // What the coach is told.
        let sections = (0...3).map { CoachReport.Section(n: $0 + 1, turn: "left", loss: nil, slowest: nil, bestSlowest: nil, isBest: false, x: 0, y: 0, from: 0, to: 1, at: Double($0) * 7, bestRun: nil, bestAt: nil, mid: nil, end: Double($0) * 7 + 7, bestMid: nil, bestEnd: nil) }
        let told = VideoCoachRequest.cones(w, run: run, runs: [run], sections: sections)
        XCTAssertEqual(told.map(\.name), (1...5).map { "cone \($0)" })
        XCTAssertEqual(told.map(\.corner), [1, 2, 2, 3, 3])
        XCTAssertEqual(told.map(\.side), [.right, .left, .left, nil, .left])
        let page = try VideoCoachRequest.page(facts: VideoCoachRequest.facts(CoachReport(time: 40), cones: 0, course: told))
        XCTAssertTrue(page.contains(#""side":"right""#) && page.contains(#""wrongSide":true"#) && page.contains("rule of the course"))
        XCTAssertFalse(page.contains("29.7") || page.contains("95.4"))

        // Kept through a file, and old files without it still open.
        XCTAssertEqual(try JSONDecoder().decode(CourseMark.self, from: JSONEncoder().encode(marks[0])), marks[0])
        XCTAssertNil(try JSONDecoder().decode(CourseMark.self, from: Data(#"{"lat":1,"lon":2,"note":"","at":3}"#.utf8)).recorded)
    }
    func testHairpinsStay() {
        // Out 30 m, around a cone with 5.5 m radius, back 30 m, around another, out again.
        var line = (0...30).map { (0.0, Double($0)) }
        for i in 1...17 { let a = Double(i) / 5.5; line.append((5.5 - 5.5 * cos(a), 30 + 5.5 * sin(a))) }
        for i in 1...30 { line.append((11, 30 - Double(i))) }
        for i in 1...17 { let a = Double(i) / 5.5; line.append((16.5 - 5.5 * cos(a), -5.5 * sin(a))) }
        for i in 1...30 { line.append((22, Double(i))) }
        XCTAssertEqual(WalkLine.keep(line.map(\.0), line.map(\.1)).points.count, line.count)
    }

    func between(_ f: [GPSFix], _ a: Double, _ b: Double) -> [GPSFix] { f.filter { $0.time >= a && $0.time <= b } }

    func testWalkedLinesTimeTheFirstRun() throws {
        let f = SampleDrive.fixes(from: 1000)
        let lap = between(f, 1005, 1030), (p, _) = try XCTUnwrap(Self.walk(lap, from: 100, cones: [200, 400]))
        let driven = zip(lap, lap.dropFirst()).reduce(0) { $0 + CourseWalk.metres($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon).far }
        XCTAssertEqual(p.length, driven, accuracy: driven * 0.05)
        XCTAssertEqual(p.marks.count, 2)
        XCTAssertLessThan(p.marks[0].at, p.marks[1].at)
        XCTAssertEqual(p.marks[0].hAcc, 1)
        XCTAssertEqual(try JSONDecoder().decode(CourseMark.self, from: Data(#"{"lat":1,"lon":2,"note":"","at":3}"#.utf8)).side, nil)
        let c = try XCTUnwrap(CourseWalk.course(p, id: "w"))
        XCTAssertEqual(try JSONDecoder().decode(Course.self, from: JSONEncoder().encode(c)), c)
        var d = RunDetector(course: c), done: Pass?
        XCTAssertTrue(d.staged(f[0]))
        for x in f { if case .finished(let q)? = d.push(x) { done = q } }
        let cut = try XCTUnwrap(CourseBuilder.cut(try XCTUnwrap(done), c))
        XCTAssertEqual(cut.start, 1005, accuracy: 0.25)
        XCTAssertEqual(cut.finish, 1030, accuracy: 0.1)
        // Moving a line along the walk, before any run.
        XCTAssertEqual(CourseWalk.metres(c.start.lat, c.start.lon, CourseBuilder.moved(c.start, along: p.pass, metres: 10).lat,
                                         CourseBuilder.moved(c.start, along: p.pass, metres: 10).lon).far, 10, accuracy: 1.5)
        let run = SavedRun(id: "r", day: "", courseId: "w", fixes: f, car: [:], start: cut.start, finish: cut.finish)
        for g in SavedRun.conePasses(p, run: run, runs: [run]) {
            XCTAssertLessThan(try XCTUnwrap(g.gap), 0.5)
            XCTAssertNil(g.side)  // Driven over it: the GPS can't tell.
            XCTAssertNil(g.best)
        }
        let wide = SavedRun(id: "r", day: "", courseId: "w", fixes: SampleDrive.fixes(from: 1000, sideways: 4), car: [:], start: cut.start, finish: cut.finish)
        let more = try p.marks.map { try XCTUnwrap(SavedRun.conePasses(WalkedPath(lat: p.lat, lon: p.lon, marks: [$0], accuracy: 1), run: wide, runs: [wide])[0].gap) }.max()!
        XCTAssertTrue((1.5...3.8).contains(more), "\(more)")
        XCTAssertNil(run.offset(to: CourseMark(lat: 30, lon: -95, at: 0)))
    }

    func testAWallIsTwoTapsAndTheWayBetween() throws {
        let deg = 6371000 * Double.pi / 180, c = cos(30 * Double.pi / 180)
        var w = CourseWalk(), t = 1_800_000_000.0
        func add(_ x: Double, _ y: Double) {
            w.push(GPSFix(time: t, lat: 30 + y / deg, lon: -95 + x / (deg * c), speed: 1.4, heading: 0, hAcc: 0.5, sats: 20, good: true)); t += 0.04
        }
        func go(_ steps: Int, _ at: (Double) -> (Double, Double)) { for i in 0...steps { let p = at(Double(i) / Double(steps)); add(p.0, p.1) } }
        XCTAssertFalse(w.wallTap())
        go(200) { _ in (0, 0) }
        XCTAssertTrue(w.setStart())
        go(300) { (0, $0 * 20) }
        // A quarter circle of 15 m radius, with a hand that sways 10 cm.
        XCTAssertTrue(w.wallTap())
        XCTAssertTrue(w.inWall)
        go(500) { u in let a = u * .pi / 2, r = 15 + 0.1 * sin(u * 120); return (15 - r * cos(a), 20 + r * sin(a)) }
        XCTAssertEqual(try XCTUnwrap(w.path()?.walls?.first).length, 23.6, accuracy: 0.8)  // Already there while walking.
        XCTAssertTrue(w.addMark())
        XCTAssertTrue(w.wallTap())
        XCTAssertFalse(w.inWall)
        go(400) { (15 + $0 * 20, 35) }
        let p = try XCTUnwrap(w.path()), one = try XCTUnwrap(p.walls?.first)
        XCTAssertEqual(p.walls?.count, 1)
        XCTAssertEqual(p.marks.count, 1)
        XCTAssertEqual(one.length, 23.6, accuracy: 0.8)
        XCTAssertEqual(one.at, 20, accuracy: 1.5)
        for (a, b) in zip(one.lat, one.lon) {
            XCTAssertEqual(hypot((b + 95) * deg * c - 15, (a - 30) * deg - 20), 15, accuracy: 0.15)
        }
        XCTAssertEqual(try JSONDecoder().decode(WalkedPath.self, from: JSONEncoder().encode(p)), p)
        w.removeWall()
        XCTAssertNil(w.path()?.walls)
        XCTAssertNil(try JSONDecoder().decode(WalkedPath.self, from: Data(#"{"lat":[1],"lon":[2],"marks":[],"accuracy":1}"#.utf8)).walls)
    }

    func testDriftAndRecordingOnTheTap() throws {
        let deg = 6371000 * Double.pi / 180
        var w = CourseWalk(), t = 1_800_000_000.0
        func add(_ seconds: Double, good: Bool = true, _ north: (Double) -> Double) {
            for i in 0..<Int((seconds * 25).rounded()) {
                w.push(GPSFix(time: t, lat: 30 + north(Double(i) / 25) / deg, lon: -95, speed: 0, heading: 0, hAcc: 0.7, sats: 20, good: good))
                t += 0.04
            }
        }
        XCTAssertNil(w.drift)
        XCTAssertFalse(w.addMark())
        add(5) { $0 * 1.4 }
        XCTAssertEqual(w.drift!, 1.4, accuracy: 0.05)
        XCTAssertTrue(w.setStart())
        add(1.1) { 7 + 0.02 * sin($0 * 12) }
        XCTAssertEqual(w.drift!, 0.04, accuracy: 0.002)
        XCTAssertTrue(w.addMark())
        XCTAssertEqual((w.marks[0].spot.lat - 30) * deg, 7, accuracy: 0.03)
        XCTAssertEqual(try XCTUnwrap(w.marks[0].drift), 0.04, accuracy: 0.002)
        // Right after a hole the drift isn't known yet, but the tap still records.
        add(1, good: false) { _ in 9 }
        add(0.5) { _ in 9 }
        XCTAssertNil(w.drift)
        XCTAssertTrue(w.addMark())
        XCTAssertEqual((w.marks[1].spot.lat - 30) * deg, 9, accuracy: 0.001)
        add(0.6) { _ in 9 }
        XCTAssertEqual(w.drift!, 0, accuracy: 0.001)
    }

    func testStagingIsSeparateFromTheStartLine() throws {
        // Stands for 2 s, then 4 m/s2 to a line 12 m on.
        let deg = 6371000 * Double.pi / 180
        func run(_ v0: Double) -> SavedRun {
            let f = (0...300).map { i -> GPSFix in
                let t = max(0, Double(i) / 25 - 2)
                return GPSFix(time: Double(i) / 25, lat: 30 + (v0 * t + 2 * t * t) / deg, lon: -95, speed: v0 + 4 * t, heading: 0, hAcc: 1, sats: 20, good: true)
            }
            return SavedRun(id: "r", day: "", courseId: "w", fixes: f, car: [:], start: 2 + 6.0.squareRoot(), finish: 12)
        }
        let g = try XCTUnwrap(run(0).staging)
        XCTAssertEqual(g.metres, 12, accuracy: 0.5)
        XCTAssertEqual(g.seconds, 6.0.squareRoot(), accuracy: 0.15)
        XCTAssertEqual(g.speed, 9.8, accuracy: 0.2)
        XCTAssertEqual((g.spot.lat - 30) * deg, 0, accuracy: 0.1)
        XCTAssertNil(g.heldRPM)
        XCTAssertNil(run(3).staging)
        // Brake and gas together until 1.9 s. From then on only one of them.
        var both = run(0)
        let t = (0..<160).map { Double($0) / 16 }
        both.car = ["brake": .init(t: t, v: t.map { $0 < 1.9 ? 40 : 0 }),
                    "throttle": .init(t: t.map { $0 + 0.03 }, v: t.map { $0 < 0.5 ? 0 : 60 }),
                    "rpm": .init(t: t, v: t.map { $0 < 1.9 ? 3200 : 5000 })]
        let h = try XCTUnwrap(both.staging)
        XCTAssertEqual(try XCTUnwrap(h.heldRPM), 3200, accuracy: 1)
        XCTAssertEqual(h.seconds, 0.1 + 6.0.squareRoot(), accuracy: 0.1)
        XCTAssertEqual(h.metres, 12, accuracy: 0.5)
        // Braking with the gas on while driving isn't staging, and neither is the brake alone.
        both.car["brake"]!.v = t.map { $0 > 3 ? 40 : 0 }
        XCTAssertNil(try XCTUnwrap(both.staging).heldRPM)
        both.car["brake"]!.v = t.map { _ in 40 }
        both.car["throttle"]!.v = t.map { $0 < 3 ? 0 : 60 }
        XCTAssertNil(try XCTUnwrap(both.staging).heldRPM)
        // The detector keeps the standstill with the run.
        let f = SampleDrive.fixes(from: 1000)
        var d = RunDetector(), done: Pass?
        for x in f { if case .finished(let q)? = d.push(x) { done = q } }
        let p = try XCTUnwrap(done), c = try XCTUnwrap(CourseBuilder.guess(from: p, id: "c")), cut = try XCTUnwrap(CourseBuilder.cut(p, c))
        XCTAssertNotNil(SavedRun(id: "r", day: "", courseId: "c", fixes: p.fixes, car: [:], start: cut.start, finish: cut.finish).staging)
    }

    func testRunCountsWhenTheCarStopsRightAfterTheFinish() throws {
        let f = SampleDrive.fixes(from: 1000), i = f.firstIndex { $0.time >= 1025 }!
        let c = Course(id: "c", start: CourseBuilder.gate(f, f.firstIndex { $0.time >= 1005 }!), finish: CourseBuilder.gate(f, i))
        var d = RunDetector(course: c), done: (Pass, Double)?
        for x in f[...(i + 25)] { if case .finished(let p)? = d.push(x) { done = (p, x.time) } }
        XCTAssertNil(done?.1)
        var x = f[i + 25]
        x.speed = 0
        for _ in 0..<100 where done == nil { x.time += 0.04; if case .finished(let p)? = d.push(x) { done = (p, x.time) } }
        let cut = try XCTUnwrap(CourseBuilder.cut(try XCTUnwrap(done).0, c))
        XCTAssertEqual(cut.finish, 1025, accuracy: 0.1)
        XCTAssertLessThan(done!.1 - cut.finish, 3.1)
    }

    func testCameraStartsWhenPullingUpToStaging() {
        let deg = 6371000 * Double.pi / 180
        // The line is at 0, driven north. y: metres north of it, x: east.
        func at(_ y: Double, _ x: Double = 0, _ v: Double = 2) -> GPSFix {
            GPSFix(time: 0, lat: 30 + y / deg, lon: -95 + x / (deg * cos(30 * .pi / 180)), speed: v, heading: 0, hAcc: 1, sats: 20, good: true)
        }
        let line = Gate(lat: 30, lon: -95, heading: 0)
        var d = RunDetector(course: Course(id: "c", start: line, finish: line))
        XCTAssertFalse(d.staged(at(-22)))
        XCTAssertTrue(d.staged(at(-19)))
        XCTAssertFalse(d.staged(at(-19, 0, 8)))
        // Stood 8 m before the line last time.
        d.staging = at(-8)
        XCTAssertFalse(d.staged(at(-19)))
        XCTAssertTrue(d.staged(at(-17.5)))
        XCTAssertTrue(d.staged(at(-8, 9)))
        XCTAssertFalse(d.staged(at(-14, 11)))
        XCTAssertTrue(d.staged(at(-5, 11)))
        XCTAssertFalse(d.staged(at(-5, 14)))
        XCTAssertFalse(RunDetector().staged(at(-1)))
    }

    func testSpacingShowsASlalomGettingTighter() {
        let deg = 6371000 * Double.pi / 180
        func spacings(_ at: [(Double, Double)]) -> [WalkedPath.Spacing?] {
            WalkedPath(lat: [], lon: [], marks: at.enumerated().map {
                CourseMark(lat: 30 + $1.1 / deg, lon: -95 + $1.0 / (deg * cos(30 * .pi / 180)), at: Double($0))
            }, accuracy: 1).spacings
        }
        // 20 m apart, then 18, then slowly closer, then a corner and a far cone.
        let s = spacings([(0, 0), (0.2, 20), (-0.2, 40.3), (0, 58.3), (0, 75.7), (0, 92.6), (15, 92.6), (15, 192.6)])
        XCTAssertNil(s[0])
        XCTAssertEqual(s[1]!.metres, 20, accuracy: 0.05)
        XCTAssertNil(s[1]!.change)
        XCTAssertNil(s[2]!.change)
        XCTAssertEqual(s[3]!.change!, -2, accuracy: 0.05)
        XCTAssertNil(s[4]!.change)
        XCTAssertEqual(s[5]!.change!, -1.1, accuracy: 0.05)
        XCTAssertNil(s[6]!.change)
        XCTAssertNil(s[7]!.change)
        XCTAssertEqual(spacings([(0, 0), (0, 15), (0, 33)])[2]!.change!, 3, accuracy: 0.05)
        XCTAssertEqual(spacings([]), [])
    }

    /// A slalom due north: cones every 20 m, passed by turns on the left and the right.
    func testSlalomSidesAndWhereARunWasWide() throws {
        let deg = 6371000 * Double.pi / 180
        func run(_ id: String, wide: Double, at cone: Int, finish: Double) -> SavedRun {
            let f = (0...250).map { i -> GPSFix in
                let y = Double(i) * 0.5, near = Int((y / 20).rounded())
                var x = 2.0 * cos(.pi * y / 20)
                if near == cone { x *= 1 + wide / 2 * max(0, cos(.pi * (y / 20 - Double(near)))) }
                return GPSFix(time: Double(i) / 25, lat: 30 + y / deg, lon: -95 + x / (deg * cos(30 * .pi / 180)), speed: 12, heading: 0, hAcc: 0.6, sats: 20, good: true)
            }
            return SavedRun(id: id, day: "", courseId: "w", fixes: f, car: [:], start: 0, finish: finish)
        }
        // GPS half a metre off between the walk and the runs.
        let marks = (1...5).map { CourseMark(lat: 30 + Double($0) * 20 / deg, lon: -95 + 0.5 / (deg * cos(30 * .pi / 180)), at: Double($0) * 20) }
        let walk = WalkedPath(lat: [30, 30.001], lon: [-95, -95], marks: marks, accuracy: 0.6)
        let best = run("a", wide: 0, at: 0, finish: 9.9), wide = run("b", wide: 1.5, at: 3, finish: 10)
        let got = SavedRun.conePasses(walk, run: wide, runs: [best, wide])
        XCTAssertEqual(got.map(\.side), [.right, .left, .right, .left, .right])
        XCTAssertEqual(got.indices.max { got[$0].wider < got[$1].wider }, 2)
        XCTAssertEqual(got[2].wider, 1.5, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(got[1].gap), 2 - 0.5 - 0.92, accuracy: 0.05)
        XCTAssertEqual(got[4].wider, 0, accuracy: 0.01)
        XCTAssertTrue(SavedRun.conePasses(walk, run: best, runs: [best, wide]).allSatisfy { $0.best == nil })
    }

    func testWalkingOverTheStartIsNotARun() throws {
        let lap = between(SampleDrive.fixes(from: 1000), 1005, 1030), (p, w) = try XCTUnwrap(Self.walk(lap, from: 100))
        var d = RunDetector(course: CourseWalk.course(p, id: "w"))
        XCTAssertEqual(w.fixes.compactMap { d.push($0) }, [])
    }

    func testTooShortOrWithoutPosition() throws {
        var w = CourseWalk()
        XCTAssertFalse(w.setStart())
        XCTAssertNil(w.path())
        let short = between(SampleDrive.fixes(from: 1000), 1005, 1007)
        XCTAssertNil(CourseWalk.course(try XCTUnwrap(Self.walk(short, from: 100)).path, id: "w"))
        w.push(short[0])
        XCTAssertTrue(w.setStart())
        XCTAssertNil(w.path())
    }

    func testLinesThatDontFitGiveWayToTheRun() throws {
        let f = SampleDrive.fixes(from: 1000), lap = between(f, 1005, 1030)
        var scout = RunDetector(), pass: Pass?
        for x in f { if case .finished(let q)? = scout.push(x) { pass = q } }
        let run = try XCTUnwrap(pass)
        // 20 m beside the course: the car misses both lines.
        var c = try XCTUnwrap(CourseWalk.course(try XCTUnwrap(Self.walk(lap, from: 100)).path, id: "w"))
        let good = c
        c.start.lon += 20 / 96_600; c.finish.lon += 20 / 96_600
        XCTAssertNil(CourseBuilder.cut(run, c))
        guard case .good(let new)? = CourseWalk.refit(c, to: run) else { return XCTFail() }
        XCTAssertNotNil(CourseBuilder.cut(run, new))
        XCTAssertNotNil(new.walk)
        // A run that stopped halfway keeps the walked lines.
        XCTAssertEqual(CourseWalk.refit(good, to: Pass(fixes: run.fixes.filter { $0.time < 1020 })), .unfinished)
    }
}

final class CueTests: XCTestCase {
    /// A plan along a drive, as coach-bridge.js would make it from the same drive.
    static func plan(_ f: [GPSFix], _ cues: [Cue]) -> CuePlan {
        let g = Gate(lat: f[0].lat, lon: f[0].lon, heading: 0)
        var s = [0.0]
        for i in f.indices.dropFirst() { s.append(s[i - 1] + CourseWalk.metres(f[i - 1].lat, f[i - 1].lon, f[i].lat, f[i].lon).far) }
        let grid = (0...Int(s.last!)).map(Double.init), p = f.map { g.position($0) }
        return CuePlan(lat: f[0].lat, lon: f[0].lon, x: SavedRun.interp(grid, s, p.map(\.across)), y: SavedRun.interp(grid, s, p.map(\.along)),
                       t: SavedRun.interp(grid, s, f.map { $0.time - f[0].time }), v: SavedRun.interp(grid, s, f.map(\.speed)), cues: cues)
    }
    func cue(_ corner: Int, _ a: CueAction, _ at: Double, until: Double? = nil) -> Cue { Cue(corner: corner, action: a, at: at, until: until, loss: 0.2, why: "") }

    func testCuesComeOnTimeAndOnce() throws {
        let f = SampleDrive.fixes(from: 1000).filter { $0.time >= 1005 && $0.time <= 1030 }
        let cues = [cue(1, .wait, 80, until: 90), cue(2, .gas, 160), cue(3, .brake, 250)], p = Self.plan(f, cues)
        var tr = CueTracker(plan: p, cues: cues, lead: 1.5), got: [(Double, CueTracker.Due)] = []
        for x in f { if let d = tr.push(x) { got.append((x.time - f[0].time, d)) } }
        XCTAssertEqual(got.map(\.1.cue), cues)
        for (t, d) in got {
            XCTAssertEqual(p.t[Int(d.cue.at)] - t, 1.5, accuracy: 0.1)
            XCTAssertEqual(d.ahead, 1.5, accuracy: 0.1)
        }
        XCTAssertEqual(got[0].1.seconds, 1.5 + p.t[90] - p.t[80], accuracy: 0.1)
        XCTAssertEqual(got[1].1.seconds, 1.2)
        // 15 % slower than last time: still about 1.5 s ahead.
        tr = CueTracker(plan: p, cues: cues, lead: 1.5)
        for x in f {
            var y = x
            y.time = f[0].time + (x.time - f[0].time) * 1.15
            y.speed /= 1.15
            if let d = tr.push(y) { XCTAssertEqual(p.t[Int(d.cue.at)] * 1.15 - (y.time - f[0].time), 1.5, accuracy: 0.12) }
        }
    }

    func testNoCueOffCourseOrTooLate() {
        let f = SampleDrive.fixes(from: 1000).filter { $0.time >= 1005 && $0.time <= 1030 }
        let cues = [cue(1, .brake, 80), cue(2, .gas, 200)], p = Self.plan(f, cues)
        func ids(_ g: [GPSFix]) -> [Int] {
            var tr = CueTracker(plan: p, cues: cues, lead: 1.5)
            return g.compactMap { tr.push($0)?.cue.corner }
        }
        // 20 m beside the course all the way.
        XCTAssertEqual(ids(f.map { var x = $0; x.lat += 30 / 111_195; x.lon += 30 / 96_000; return x }), [])
        // Reception gone from before the first cue until just past it: only the second one.
        let t = p.t[80] + f[0].time
        XCTAssertEqual(ids(f.filter { $0.time < t - 1.7 || $0.time > t - 0.2 }), [2])
        XCTAssertEqual(ids([]), [])
    }

    func testTonesAreShortAndDifferent() {
        for a in CueAction.allCases {
            let s = CueTone.samples(a), w = CueTone.wav(a)
            XCTAssertLessThan(Double(s.count) / CueTone.rate, 0.6)
            XCTAssertGreaterThan(s.map { abs(Int($0)) }.max()!, 20000)
            XCTAssertEqual(s.first, 0)
            XCTAssertLessThan(abs(Int(s.last!)), 1500)
            XCTAssertEqual(w.count, 44 + 2 * s.count)
        }
        XCTAssertEqual(Set(CueAction.allCases.map(CueTone.wav)).count, 4)
    }

    /// Each real run with the cues that coach.test.mjs made from the run before it (CUE_OUT).
    func testReplayRealRuns() throws {
        guard let dir = ProcessInfo.processInfo.environment["CUE_DIR"] else { throw XCTSkip("CUE_DIR not set") }
        let data = try Data(contentsOf: URL(fileURLWithPath: dir + ".json"))
        let runs = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        for (prev, run) in zip(runs, runs.dropFirst()) {
            let ch = run["ch"] as! [String: [Double]], id = prev["id"] as! String
            let p = try JSONDecoder().decode(CuePlan.self, from: Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(id).cues.json")))
            var tr = CueTracker(plan: p, cues: p.cues, lead: 1.5), fired: [(Double, CueTracker.Due)] = [], g = Gate(lat: p.lat, lon: p.lon, heading: 0)
            g.halfWidth = 0
            let f = ch["v"]!.indices.map { GPSFix(time: Double($0) / 20, lat: ch["lat"]![$0], lon: ch["lon"]![$0], speed: ch["v"]![$0], heading: 0, hAcc: 1, sats: 20, good: true) }
            for x in f { if let d = tr.push(x) { fired.append((x.time, d)) } }
            for (t, d) in fired {
                let i = Int(d.cue.at), near = f.filter { $0.time > t - 1 && $0.time < t + 5 }
                    .min { let a = g.position($0), b = g.position($1); return hypot(a.across - p.x[i], a.along - p.y[i]) < hypot(b.across - p.x[i], b.along - p.y[i]) }!
                print(String(format: "CUE corner %d %@ at %.0f m: %.2f s before the spot", d.cue.corner, d.cue.action.rawValue, d.cue.at, near.time - t))
                XCTAssertEqual(near.time - t, 1.5, accuracy: 0.4)
            }
            print("CUE planned \(p.cues.count) given \(fired.count)")
        }
    }
}

final class OverlayTests: XCTestCase {
    /// The example drive with made-up car data, to look at every gauge.
    static func demo(car: Bool = true) throws -> SavedRun {
        let f = SampleDrive.fixes(from: 1000)
        var d = RunDetector(), done: Pass?
        for x in f { if case .finished(let p)? = d.push(x) { done = p } }
        let p = try XCTUnwrap(done), c = try XCTUnwrap(CourseBuilder.guess(from: p, id: "c")), cut = try XCTUnwrap(CourseBuilder.cut(p, c))
        var r = SavedRun(id: "r", day: "", courseId: "c", fixes: p.fixes, car: [:], start: cut.start, finish: cut.finish)
        guard car else { return r }
        let t = stride(from: p.fixes[0].time, through: p.fixes.last!.time, by: 1.0 / 16).map { $0 }, m = r.motion(t)
        let gear = m.v.map { $0 < 8 ? 1.0 : $0 < 15 ? 2 : 3 }
        func put(_ ch: CarChannel, _ v: [Double]) { r.car[ch.rawValue] = .init(t: t, v: v) }
        put(.gear, gear)
        put(.rpm, zip(m.v, gear).map { min(6900, max(900, $0 * [0, 760, 440, 300][Int($1)])) })
        put(.throttle, m.ax.map { $0 > 0 ? min(100, 20 + $0 * 220) : 0 })
        put(.brake, m.ax.map { $0 < -0.1 ? -$0 * 90 : 0 })
        put(.steer, m.ay.map { -$0 * 110 })
        put(.abs, m.ax.map { $0 < -0.45 ? 1 : 0 })
        put(.esp, m.ay.map { _ in 0 })
        put(.lock, m.ax.map { min(100, max(0, $0 * 200)) })
        return r
    }

    func testFrames() throws {
        let r = try Self.demo(), d = OverlayData(r, delta: RunDelta(run: "x", t: [0, r.time], d: [0, 0.8]), rival: "run 2")
        var f = d.frame(at: -0.5)
        XCTAssertEqual(f.phase, .before)
        XCTAssertEqual(f.time, 0)
        XCTAssertNil(f.delta)
        f = d.frame(at: r.time / 2)
        XCTAssertEqual(f.phase, .running)
        XCTAssertEqual(try XCTUnwrap(f.delta), 0.4, accuracy: 0.001)
        let i = r.fixes.firstIndex { $0.time >= r.start + r.time / 2 }!
        XCTAssertEqual(f.mph, r.fixes[i].speed * 2.23694, accuracy: 0.5)
        XCTAssertTrue((1...3).contains(try XCTUnwrap(f.gear)))
        f = d.frame(at: r.time + 60)
        XCTAssertEqual(f.phase, .finished)
        XCTAssertEqual(f.time, r.time)
        XCTAssertEqual(try XCTUnwrap(f.delta), 0.8, accuracy: 0.001)
        // The wheel turns the right way whatever sign the car sends.
        var other = r
        other.car["steer"]!.v = r.car["steer"]!.v.map { -$0 }
        for t in stride(from: 2.0, to: r.time, by: 1.5) {
            let a = d.frame(at: t), b = OverlayData(other).frame(at: t)
            XCTAssertEqual(try XCTUnwrap(a.steer), try XCTUnwrap(b.steer), accuracy: 0.01)
            if abs(a.g.x) > 0.3 { XCTAssertGreaterThan(a.g.x * a.steer!, 0) }
        }
        // Without the car there are still speed, g and the map.
        f = OverlayData(try Self.demo(car: false)).frame(at: 5)
        XCTAssertNil(f.rpm)
        XCTAssertNil(f.abs)
        XCTAssertGreaterThan(f.mph, 10)
    }

    func testNothingLeavesThePicture() throws {
        for car in [true, false] {
            let r = try Self.demo(car: car), d = OverlayData(r, delta: RunDelta(run: "x", t: [0, r.time], d: [0, 0.8]), rival: "run 2")
            for format in Overlay.Format.allCases {
                for t in stride(from: -2.0, through: r.time + 3, by: 0.7) {
                    let all = Overlay.shapes(d, d.frame(at: t), format, parts: Set(Overlay.Part.allCases))
                    for s in all {
                        guard case .box(let x, let y, let w, let h, _, _, _, _) = s else { continue }
                        XCTAssertTrue(x >= 0 && y >= 0 && x + w <= format.size.w && y + h <= format.size.h, "\(format) \(s)")
                        // The part of a Reel that captions and buttons cover.
                        if format == .tall, w < 1000 { XCTAssertTrue(y + h <= 1600 && x + w <= 960, "\(s)") }
                    }
                }
                XCTAssertTrue(format == .tall || Overlay.shapes(d, d.frame(at: 5), format, parts: []).isEmpty)
            }
        }
    }

    /// OVERLAY_OUT: writes pictures to look at.
    func testWriteSVG() throws {
        guard let out = ProcessInfo.processInfo.environment["OVERLAY_OUT"] else { throw XCTSkip("OVERLAY_OUT not set") }
        for (name, car) in [("car", true), ("gps", false)] {
            let r = try Self.demo(car: car), d = OverlayData(r, delta: RunDelta(run: "x", t: [0, r.time * 0.6, r.time], d: [0, -0.31, 0.22]), rival: "run 2")
            for format in Overlay.Format.allCases {
                // Mid-corner, hard on the brakes, finished.
                let brake = stride(from: 2.0, to: r.time, by: 0.05).min { d.frame(at: $0).g.y < d.frame(at: $1).g.y }!
                for (k, t) in [("a", r.time * 0.5), ("b", brake), ("c", r.time + 1)] {
                    try Self.svg(Overlay.shapes(d, d.frame(at: t), format, parts: Set(Overlay.Part.allCases)), format.size)
                        .write(toFile: "\(out)/\(name)-\(format.rawValue)-\(k).svg", atomically: true, encoding: .utf8)
                }
            }
        }
    }
    static func svg(_ shapes: [OverlayShape], _ size: (w: Double, h: Double)) -> String {
        func css(_ c: OverlayInk?) -> String { c.map { "rgba(\(Int($0.r * 255)),\(Int($0.g * 255)),\(Int($0.b * 255)),\($0.a))" } ?? "none" }
        func pts(_ p: [OverlayPoint]) -> String { p.map { String(format: "%.1f,%.1f", $0.x, $0.y) }.joined(separator: " ") }
        return "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 \(size.w) \(size.h)'>" + shapes.map { s -> String in
            switch s {
            case .line(let p, let c, let w): return "<polyline points='\(pts(p))' fill='none' stroke='\(css(c))' stroke-width='\(w)' stroke-linecap='round' stroke-linejoin='round'/>"
            case .area(let p, let c): return "<polygon points='\(pts(p))' fill='\(css(c))'/>"
            case .box(let x, let y, let w, let h, let r, let fill, let edge, let width):
                return "<rect x='\(x)' y='\(y)' width='\(w)' height='\(h)' rx='\(r)' fill='\(css(fill))' stroke='\(css(edge))' stroke-width='\(width)'/>"
            case .disc(let p, let r, let c): return "<circle cx='\(p.x)' cy='\(p.y)' r='\(r)' fill='\(css(c))'/>"
            case .text(let t, let x, let y, let size, let a, let c):
                return "<text x='\(x)' y='\(y)' font-size='\(size)' text-anchor='\(a == .left ? "start" : a == .right ? "end" : "middle")' fill='\(css(c))'>\(t)</text>"
            }
        }.joined(separator: "\n") + "</svg>"
    }
}

/// Replays real RaceChrono exports if TRACK_CSV_DIR points at a folder of them, and
/// compares this code's times with RaceChrono's. Nobody's GPS tracks live in this repo.
/// A day shared from the phone: TRACK_DAY=<unpacked folder>. Shows the walked line and what every session's log does now.
final class RealDayTests: XCTestCase {
    func testDay() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["TRACK_DAY"] else { throw XCTSkip("no TRACK_DAY") }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir).sorted()
        var course = try JSONDecoder().decode(Course.self, from: Data(contentsOf: URL(fileURLWithPath: "\(dir)/course.json")))
        for f in files where f.hasPrefix("walk_") {
            let rec = try JSONDecoder().decode(WalkRecord.self, from: Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(f)")))
            let old = try XCTUnwrap(course.walk)
            // The taps again, by their exact positions.
            var w = CourseWalk(), begun = false
            for f in rec.fixes {
                w.push(f)
                func here(_ lat: Double, _ lon: Double) -> Bool { f.lat == lat && f.lon == lon }
                if !begun, here(old.lat[0], old.lon[0]) { begun = w.setStart() }
                guard begun else { continue }
                for m in old.marks where here(m.lat, m.lon) && !w.marks.contains(where: { $0.spot.lat == f.lat && $0.spot.lon == f.lon }) { _ = w.addMark() }
                for x in old.walls ?? [] where w.inWall ? here(x.lat.last!, x.lon.last!) : here(x.lat[0], x.lon[0]) { _ = w.wallTap(); break }
                if here(old.lat.last!, old.lon.last!) { break }
            }
            let new = try XCTUnwrap(w.path())
            print("walk: \(Int(old.length)) m before, \(Int(new.length)) m now, \(new.marks.count) cones, \(new.walls?.count ?? 0) walls")
            course = try XCTUnwrap(CourseWalk.course(new, id: course.id))
            if let out = env["TRACK_OUT"] {
                let m = try XCTUnwrap(LiveMap(course, run: nil)), b = m.box(nil)
                func line(_ p: [OverlayPoint], _ c: String, _ w: Double) -> String { "<polyline fill='none' stroke='\(c)' stroke-width='\(w)' points='\(p.map { "\($0.x),\(-$0.y)" }.joined(separator: " "))'/>" }
                let was = line(zip(old.lat, old.lon).map { m.point($0, $1) }, "#c33", 0.5), s = line(m.line, "#0af", 0.8) + line(m.start, "#0c0", 0.6) + line(m.finish, "#fff", 0.6)
                let rest = m.walls.map { line($0, "orange", 0.8) }.joined() + m.cones.map { "<circle r='0.8' fill='orange' cx='\($0.x)' cy='\(-$0.y)'/>" }.joined()
                let box = "\(b.x0) \(-b.y1) \(b.x1 - b.x0) \(b.y1 - b.y0)"
                try "<svg xmlns='http://www.w3.org/2000/svg' width='1000' viewBox='\(box)'><rect x='-999' y='-999' width='1999' height='1999' fill='#05091c'/>\(was)\(s)\(rest)</svg>".write(toFile: "\(out)/walk.svg", atomically: true, encoding: .utf8)
            }
        }
        for f in files where f.hasPrefix("log_") {
            var d = RunDetector(course: course), live = LiveRun(), last: LiveRun.Phase?, t0: Double?, car: [String: SavedRun.Car] = [:]
            print(f)
            for l in try String(contentsOfFile: "\(dir)/\(f)", encoding: .utf8).split(separator: "\n") {
                if l.hasPrefix("C,") {
                    let v = l.split(separator: ",")
                    for kv in v.dropFirst(3) {
                        let p = kv.split(separator: "=")
                        car[String(p[0]), default: .init()].t.append(Double(v[1])!)
                        car[String(p[0])]!.v.append(Double(p[1])!)
                    }
                }
                guard l.hasPrefix("G,") else { continue }
                let v = l.dropFirst(2).split(separator: ",").compactMap { Double($0) }
                guard v.count == 8 else { continue }
                let x = GPSFix(time: v[0], lat: v[1], lon: v[2], speed: v[3], heading: v[4], hAcc: v[5], sats: Int(v[6]), good: v[7] == 1)
                let e = d.push(x)
                live.push(x, d, e)
                t0 = t0 ?? x.time
                var p = live.phase
                if case .toStart = p { p = .toStart(0) }
                if p != last { print(String(format: "  %5.1f s, run time %.2f: ", x.time - t0!, live.time) + "\(p) \(live.miss.map { "\($0)" } ?? "")"); last = p }
                if case .finished(let pass)? = e, let c = CourseBuilder.cut(pass, course) {
                    print(String(format: "  time %.3f", c.finish - c.start))
                    // Car data up to here. The run as the app would have saved it.
                    let run = SavedRun(id: "r\(Int(c.start * 1000))", day: "", courseId: course.id, fixes: pass.fixes, car: car, start: c.start, finish: c.finish)
                    if let out = env["TRACK_OUT"] { try run.raceChronoCSV().write(toFile: "\(out)/\(run.id).csv", atomically: true, encoding: .utf8) }
                }
            }
        }
    }
}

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
        var course: Course?, auto: Course?, walked: Course?, runs: [[String: Any]] = [], saved: [SavedRun] = []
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
            // Walked before the first run, with a wandering receiver: how far off are the times?
            if walked == nil, let w = WalkTests.walk(f.filter { lap.contains($0.time) }, from: 100) { walked = CourseWalk.course(w.path, id: "w") }
            if let w = walked, let c = CourseBuilder.cut(Pass(fixes: f), w) { line += String(format: " walkedLines=%.3f", c.finish - c.start) }
            print(line)
            if let m = mine {
                let r = SavedRun(id: "r\(Int(m.start * 1000))", day: "", courseId: "rc", fixes: f, car: [:], start: m.start, finish: m.finish)
                runs.append(r.coachRun())
                saved.append(r)
                if let out { try r.raceChronoCSV().write(toFile: "\(out)/\(u.lastPathComponent)", atomically: true, encoding: .utf8) }
            }
        }
        if let line = IdealLine(runs: saved, walk: nil) {
            let g = line.grip
            print(String(format: "csv ideal %.2f from %.2f, lateral %.2f brake %.2f drive %.2f g", line.time, line.from, g.lateral / 9.81, g.brake / 9.81, g.drive / 9.81))
            XCTAssertTrue((0..<line.from * 0.1).contains(line.gain))
            for r in saved {
                guard let f = line.follow(r) else { print("csv no follow \(r.id)"); continue }
                print(String(format: "csv %.2f, model on its line %.2f, widest %.1f m", r.time, f.model.last!, f.left.map(abs).max()!))
            }
        }
        if let out { try JSONSerialization.data(withJSONObject: runs).write(to: URL(fileURLWithPath: "\(out)/runs.json")) }
    }
}

final class PhoneHeatTests: XCTestCase {
    func testDoesLessWhenHot() {
        XCTAssertEqual(PhoneHeat(rawValue: 2), .hot)  // ProcessInfo.ThermalState.serious
        XCTAssertTrue(PhoneHeat.warm.getsFullVideos && PhoneHeat.hot.getsVideos)
        XCTAssertFalse(PhoneHeat.hot.getsFullVideos || PhoneHeat.critical.getsVideos)
        XCTAssertGreaterThan(PhoneHeat.cool.darkAfter, PhoneHeat.hot.darkAfter)
        XCTAssertNil(PhoneHeat.warm.warning(charging: true))
        XCTAssertTrue(PhoneHeat.hot.warning(charging: true)!.contains("Unplug"))
        XCTAssertFalse(PhoneHeat.critical.warning(charging: false)!.contains("Unplug"))
    }
}

final class IdealLineTests: XCTestCase {
    private func run(_ id: String, sideways: Double = 0, slow: [(ClosedRange<Double>, Double)] = []) -> SavedRun {
        let f = SampleDrive.fixes(from: 1000, sideways: sideways, slow: slow)
        return SavedRun(id: id, day: "", courseId: "c", fixes: f, car: [:], start: 1005, finish: 1005 + 28)
    }
    /// What the walk leaves behind: a wall beside the first run, `left` metres from the middle of the car.
    private func wall(_ r: SavedRun, _ time: ClosedRange<Double>, left: Double) -> ConeWall {
        let deg = 6371000 * Double.pi / 180, f = r.fixes.filter { time.contains($0.time) }
        let p = f.map { x -> (Double, Double) in
            let h = x.heading * .pi / 180
            return (x.lat + left * sin(h) / deg, x.lon - left * cos(h) / (deg * cos(x.lat * .pi / 180)))
        }
        return ConeWall(lat: p.map(\.0), lon: p.map(\.1), at: 0)
    }
    /// Metres from the middle of the ideal line's car to the wall, at the closest point.
    private func clear(_ l: IdealLine, _ w: ConeWall) -> Double {
        let zero = Gate(lat: l.lat, lon: l.lon, heading: 0)
        return zip(w.lat, w.lon).map { a, b -> Double in
            let p = zero.position(GPSFix(time: 0, lat: a, lon: b, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
            return l.x.indices.map { hypot(l.x[$0] - p.across, l.y[$0] - p.along) }.min()!
        }.min()!
    }

    func testGainsFromTheLineOnly() throws {
        let a = run("a"), b = run("b", sideways: 1.5)
        let line = try XCTUnwrap(IdealLine(runs: [a, b], walk: nil))
        XCTAssertEqual(line.from, 28, accuracy: 0.3)
        XCTAssertGreaterThan(line.gain, 0.05)
        XCTAssertLessThan(line.gain, 3)
        let f = try XCTUnwrap(line.follow(a)), g = try XCTUnwrap(line.follow(b))
        // Inside the strip that was driven, with a little room.
        XCTAssertLessThan(zip(f.left, g.left).map { min(abs($0), abs($1)) }.max()!, 1.5 + 2 * IdealLine.beyondWithoutCones)
        XCTAssertEqual(f.t.last!, 28, accuracy: 0.1)  // Two metres are 0.08 s here.
        XCTAssertEqual(f.model.last!, 28, accuracy: 0.4)
        XCTAssertEqual(f.x.count, line.x.count)
        XCTAssertNil(IdealLine(runs: [], walk: nil))
        // Another course.
        let far = SavedRun(id: "x", day: "", courseId: "c", fixes: a.fixes.map { var q = $0; q.lat += 0.01; return q }, car: [:], start: a.start, finish: a.finish)
        XCTAssertNil(line.follow(far))
    }

    func testStaysInsideAWall() throws {
        let a = run("a"), b = run("b", sideways: 1.5), free = try XCTUnwrap(IdealLine(runs: [a, b], walk: nil))
        // On both sides in turn, along the whole middle of the course.
        for side in [2.2, -2.2] {
            let w = wall(a, 1010...1022, left: side)
            var walk = WalkedPath(lat: [], lon: [], accuracy: 0.2)
            walk.walls = [w]
            let line = try XCTUnwrap(IdealLine(runs: [a], walk: walk))
            XCTAssertGreaterThan(clear(line, w), SavedRun.halfCar + IdealLine.coneRoom - 0.1, "\(side)")
            // With an edge that is known, the line may use the room up to it.
            XCTAssertGreaterThan(line.gain, 0.05)
            let p = SavedRun.wallPasses(walk, run: a, runs: [a, b])
            XCTAssertEqual(p[0].side, side > 0 ? .left : .right)
            XCTAssertEqual(try XCTUnwrap(p[0].gap), 2.2 - SavedRun.halfCar, accuracy: 0.15)
        }
        XCTAssertGreaterThan(free.gain, 0)
    }

    func testTipsNameTheCornerAndTheSide() throws {
        let a = run("a"), line = try XCTUnwrap(IdealLine(runs: [a, run("b", sideways: 1.5)], walk: nil))
        var f = try XCTUnwrap(line.follow(a))
        // Two metres too far left through one corner, and 0.4 s slower by the model.
        let n = f.left.count
        for i in 0..<n { f.left[i] = (100...140).contains(i) ? 2 : 0; f.model[i] = line.t[i] + (i > 120 ? 0.4 : 0) }
        func section(_ k: Int, _ r: ClosedRange<Int>) -> CoachReport.Section {
            .init(n: k, turn: "left", loss: nil, slowest: 10, bestSlowest: 11, isBest: true, x: 0, y: 0, from: 0, to: 1, at: f.t[r.lowerBound],
                  bestRun: "a", bestAt: 0, mid: f.t[(r.lowerBound + r.upperBound) / 2], end: f.t[r.upperBound], bestMid: 0, bestEnd: 0)
        }
        let tips = line.tips(f, sections: [section(1, 10...60), section(2, 100...140), section(3, 180...220)])
        XCTAssertEqual(tips.map(\.corner), [2])
        XCTAssertEqual(tips[0].seconds, 0.4, accuracy: 0.03)
        XCTAssertTrue(tips[0].title.contains("7 ft farther right"), tips[0].title)
        XCTAssertTrue(tips[0].detail.contains("mph"))
    }

    func testOverlayShowsTheLine() throws {
        let a = run("a"), line = try XCTUnwrap(IdealLine(runs: [a, run("b", sideways: 1.5)], walk: nil)), f = try XCTUnwrap(line.follow(a))
        let d = OverlayData(a, ideal: line), x = d.frame(at: f.t[100])
        XCTAssertEqual(try XCTUnwrap(x.line), f.left[100], accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(x.idealMph), line.v[100] * 2.23694, accuracy: 0.5)
        XCTAssertNil(d.frame(at: -1).line)
        XCTAssertEqual(d.ideal.count, line.x.count)
        // The same map as the run itself.
        let near = d.ideal.map { p in d.path.map { hypot($0.x - p.x, $0.y - p.y) }.min()! }.max()!
        XCTAssertLessThan(near, 3)
        XCTAssertNotEqual(Overlay.shapes(d, x, .wide, parts: [.line]).count, 0)
        XCTAssertTrue(Overlay.shapes(OverlayData(a), OverlayData(a).frame(at: 5), .wide, parts: [.line]).isEmpty)
        if let out = ProcessInfo.processInfo.environment["OVERLAY_OUT"] {
            let wide = f.left.indices.max { abs(f.left[$0]) < abs(f.left[$1]) }!
            for format in Overlay.Format.allCases {
                try OverlayTests.svg(Overlay.shapes(d, d.frame(at: f.t[wide]), format, parts: Set(Overlay.Part.allCases)), format.size)
                    .write(toFile: "\(out)/line-\(format.rawValue).svg", atomically: true, encoding: .utf8)
            }
        }
    }
}

final class VideoCoachTests: XCTestCase {
    private func section(_ n: Int, loss: Double?, best: String, slowest: Double = 10) -> CoachReport.Section {
        let at = Double(n) * 5
        return .init(n: n, turn: "left", loss: loss, slowest: slowest, bestSlowest: 11, isBest: best == "me", x: 0, y: 0, from: 0, to: 1,
                     at: at, bestRun: best, bestAt: at - 0.2, mid: at + 1, end: at + 3, bestMid: at + 0.9, bestEnd: at + 2.8)
    }

    func testLooksAtTheCornersThatLostTheMost() {
        let r = CoachReport(time: 40, best: 39, compared: 3, sections: [
            section(1, loss: 0.1, best: "a"), section(2, loss: 0, best: "me"), section(3, loss: 0.4, best: "b"),
            section(4, loss: 0.2, best: "a"), section(5, loss: 0.3, best: "a"), section(6, loss: nil, best: "a")])
        let l = VideoCoachRequest.looks(r, run: "me") { $0 == "a" }
        XCTAssertEqual(l.map(\.corner), [3, 4, 4, 5, 5])
        XCTAssertEqual(l.map(\.best), [false, false, true, false, true])
        XCTAssertEqual(l[0].times, [14.5, 15.5, 16, 17])
        // Slowest where it begins, like a corner right after the start: four different pictures.
        XCTAssertEqual(VideoCoachRequest.times(at: 0, mid: 0, end: 12), [0, 3, 6, 9])
        // First run: the four slowest corners, alone.
        let first = CoachReport(time: 40, compared: 1, sections: (1...6).map { section($0, loss: 0, best: "me", slowest: Double(20 - $0)) })
        XCTAssertEqual(VideoCoachRequest.looks(first, run: "me") { _ in true }.map(\.corner), [3, 4, 5, 6])
    }

    func testRequestHasThePicturesAndNoPosition() throws {
        let r = CoachReport(time: 40, best: 39, compared: 2, plan: [.init(corner: 1, loss: 0.1, title: "Brake later", why: "w", how: "h")],
                            sections: [section(1, loss: 0.1, best: "a")], path: .init(x: [0], y: [0], lat: 12.345678, lon: 98.765432))
        let looks = VideoCoachRequest.looks(r, run: "me") { _ in true }
        let body = try VideoCoachRequest.body(facts: VideoCoachRequest.facts(r, cones: 1), pictures: looks.map { ($0, [Data([1, 2]), Data([3])]) })
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(j["model"] as? String, "claude-opus-5-6")
        let content = try XCTUnwrap((j["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.compactMap { $0["type"] as? String }, ["text", "image", "image", "text", "image", "image", "text"])
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertFalse(text.contains("12.34") || text.contains("98.76"))
        XCTAssertTrue(text.contains("Brake later"))
        let page = try VideoCoachRequest.page(facts: VideoCoachRequest.facts(r, cones: 1))
        var odd = r
        odd.time = 30.524999999999999
        XCTAssertTrue(try VideoCoachRequest.page(facts: VideoCoachRequest.facts(odd, cones: 0)).contains("30.525"))
        XCTAssertNil(page.range(of: #"\.\d{4,}"#, options: .regularExpression))
        XCTAssertTrue(page.contains("Brake later") && !page.contains("12.34") && !page.contains("unclear:"))
        if let out = ProcessInfo.processInfo.environment["TRACK_OUT"] { try body.write(to: URL(fileURLWithPath: out + "/request.json")) }
    }

    func testAnswers() throws {
        func reply(_ stop: String, _ text: String) -> Data {
            try! JSONSerialization.data(withJSONObject: ["stop_reason": stop, "usage": ["input_tokens": 30000, "output_tokens": 3000],
                                                         "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": text]]])
        }
        let c = #"{"corner":3,"title":"Turn in earlier","seen":"s","next":"n"}"#
        let a = try VideoCoachRequest.answer(reply("end_turn", #"{"summary":"Good.","changes":[\#(c),\#(c),\#(c)],"unclear":""}"#), status: 200)
        XCTAssertEqual(a.changes.count, 2)
        XCTAssertEqual(try XCTUnwrap(a.cost), 0.18, accuracy: 1e-9)
        func fails(_ d: Data, _ status: Int, _ part: String, again: Bool, line: UInt = #line) {
            XCTAssertThrowsError(try VideoCoachRequest.answer(d, status: status), line: line) { e in
                let f = e as? VideoCoachRequest.Failure
                XCTAssertTrue(f?.text.contains(part) == true, "\(e)", line: line)
                XCTAssertEqual(f?.again, again, line: line)
            }
        }
        fails(reply("end_turn", "{"), 200, "incomplete", again: true)
        fails(reply("schema_enforcement_failed", "{}"), 200, "incomplete", again: true)
        fails(reply("refusal", ""), 200, "didn't answer", again: false)
        fails(Data(#"{"error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#.utf8), 400, "used up", again: false)
        fails(Data(#"{"error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8), 401, "API key", again: false)
        fails(Data("busy".utf8), 529, "busy", again: true)
    }

    func testRunsSavedBeforeStillOpen() throws {
        var r = SavedRun(id: "r1", day: "d", courseId: "c", fixes: [], car: [:], start: 0, finish: 40)
        XCTAssertNil(try JSONDecoder().decode(SavedRun.self, from: JSONEncoder().encode(r)).advice)
        r.advice = VideoAdvice(summary: "s", changes: [], unclear: "", cost: 0.2)
        XCTAssertEqual(try JSONDecoder().decode(SavedRun.self, from: JSONEncoder().encode(r)).advice, r.advice)
    }
}
