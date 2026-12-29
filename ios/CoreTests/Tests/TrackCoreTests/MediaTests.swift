import XCTest
@testable import TrackCore

/// Two real lists from an Osmo Action 6, as published with Osmosis
/// (github.com/KonradIT/osmosis, MIT, app/src/test/resources/manifests).
private let cardList = [UInt8](Data(base64Encoded: "AwAAABoGAABJOBFdAMAkAMAAEAAAAAAAAP4ZBgAAAP4AAwECAQAACP8BAAAAZAAAAA4BAABkAAAAAgC6AQAAAAAKAAAAAgABAA8AHxAAAAABAAAAgBwAAGAVAAAWAAAAACUHAAAAAQEBC0RKSQAAAAAAAAAAAACKAQMAAAADQAAAEgEAEwANHURKSV8yMDI2MDgxNzA3MDIxOV8wMDAzX0QuSlBHGiwAAAABRENJTS9ESklfMDAxL0RKSV8yMDI2MDgxNzA3MDIxOV8wMDAzX0QAGwgAAAABAQAAGjAAAAACTUlTQy9USE0vREpJXzAwMS9ESklfMjAyNjA4MTcwNzAyMTlfMDAwM19EABsKAAAAAgIBFAIVAC04EV1T15cHgAAQAAoAA30D/xkGAAAAQAEDAAGtRlTeBAAAAQEABwAQAAoAA2hxemkAAAAAAAAAAAAXABgzAAAAMHUAAOkDAAAwdQAA6QMAAA0pGxMANBsTAAcBNQAAGAERAAAAAAAxBQAAAAABAAAhBQAAAAAiBQAAAAAmBQAAAAAoBgAAAAEAHAUAAAABKwUAAAAALAUAAAAQLgUAAAADC0RKSQAAAAAAAAAAAACKAQIAAAACQAAAEgEAEwANHURKSV8yMDI2MDgxNzA3MDEyNl8wMDAyX0QuTVA0GiwAAAABRENJTS9ESklfMDAxL0RKSV8yMDI2MDgxNzA3MDEyNl8wMDAyX0QAGwoAAAACAQADEhMaMAAAAAJNSVNDL1RITS9ESklfMDAxL0RKSV8yMDI2MDgxNzA3MDEyNl8wMDAyX0QAGwoAAAACAgEUAhUAGDgRXa6mgQJAABAACQACEAP/GQYAAAA8AQMAAW8T6hYEAAABAQAHABAACQACBM3SegAAAAAAAAAAABcAGDMAAACoYQAA6AMAAKhhAADoAwAADwMbEwgNGxMAGQElAAAYARAAAAAAADEEAAAAAAEAACEFAAAAACIFAAAAACYFAAAAACgGAAAAAQAcBQAAAAErBQAAAAAsBQAAABALREpJAAAAAAAAAAAAAIoBAQAAAAFAAAASAQATAAwBDR1ESklfMjAyNjA4MTcwNzAwNDhfMDAwMV9ELk1QNBosAAAAAURDSU0vREpJXzAwMS9ESklfMjAyNjA4MTcwNzAwNDhfMDAwMV9EABsKAAAAAgEAAxITGjAAAAACTUlTQy9USE0vREpJXzAwMS9ESklfMjAyNjA4MTcwNzAwNDhfMDAwMV9EABsKAAAAAgIBFAIVAA==")!)
private let builtInList = [UInt8](Data(base64Encoded: "AgAAABQEAABxOBFdAEArAIAAEEAAAAAAAP4ZBgAAAP4AAwACAQAACP8BAAAAZAAAABgBAABkAAAAAgAvAgAAAAAKAAAAAgABAA8AHxAAAAABAAAAgBwAAGAVAAAWAAAAACUHAAAAAQEBC0RKSQAAAAAAAAAAAACKAQIAAAACQAAAEgEAEwANHURKSV8yMDI2MDgxNzA3MDMzNV8wMDAyX0QuSlBHGiwAAAABRENJTS9ESklfMDAxL0RKSV8yMDI2MDgxNzA3MDMzNV8wMDAyX0QAGwgAAAABAQAAGjAAAAACTUlTQy9USE0vREpJXzAwMS9ESklfMjAyNjA4MTcwNzAzMzVfMDAwMl9EABsKAAAAAgIBFAIVAGY4EV1T7FoCQAAQQAkAAhAD/xkGAAAAPAEDAQHu6LIhBAAAAQEABwAQAAkAAgTWJH0AAAAAAAAAAAAXABgzAAAAqGEAAOgDAACoYQAA6AMAABAaHRMKJB0TADsBDAAA8AAQAAAAAAAxBwAAAAABAAAhBQAAAAAiBQAAAAAmBQAAAAAoBgAAAAEAHAUAAAABKwUAAAAALAUAAAAQC0RKSQAAAAAAAAAAAACKAQEAAAABQAAAEgEAEwAMAQ0dREpJXzIwMjYwODE3MDcwMzEyXzAwMDFfRC5NUDQaLAAAAAFEQ0lNL0RKSV8wMDEvREpJXzIwMjYwODE3MDcwMzEyXzAwMDFfRAAbCgAAAAIBAAMSExowAAAAAk1JU0MvVEhNL0RKSV8wMDEvREpJXzIwMjYwODE3MDcwMzEyXzAwMDFfRAAbCgAAAAICARQCFQA=")!)

private func hex(_ s: String) -> [UInt8] {
    let c = Array(s); return stride(from: 0, to: c.count, by: 2).map { UInt8(String(c[$0...($0 + 1)]), radix: 16)! }
}

final class MediaTests: XCTestCase {
    /// Example messages from Osmosis' MEDIA_PROTOCOL.md, captured from DJI's own app.
    func testMessagesMatchDJIsApp() {
        func raw(_ f: Duml.Frame) -> [UInt8] { Duml.encode(f) }
        func body(_ s: String) -> [UInt8] { Array(hex(s).dropFirst(11).dropLast(2)) }
        XCTAssertEqual(ClipList.ask(1, .card), body("553704f9020100a04000264a002a10010000000000010000002d000d0100ffffffffffffffff0001000000000000000000000000008185"))
        XCTAssertEqual(ClipList.release(1), body("551b0475020100a04000264a040e10010000000000010000008d86"))
        XCTAssertEqual(DJIPairing.open.payload, body("550f04a202f01bcb40002b04009ab9"))
        XCTAssertEqual(DJIPairing.appInfo, body("554b0402024800a08000810041505000000000000000000000000000000000000000000000000000000000000000000000000000020000000000000000020800000000000000000000ad80"))
        for s in ["550f04a202f01bcb40002b04009ab9", "550f04a202f01bcb40002b0101abd6", "550d0433020700a04007077472",
                  "553304c2020700a0400745203238346165356238643736623333373561303461363431376164373162656133046f736d6f8c02",
                  "551c041b022800a0400088170008237b41505000000000000002d9e6"] {
            let f = Duml.scan(hex(s))
            XCTAssertEqual(f.count, 1, s)
            XCTAssertEqual(f.first.map(raw), hex(s))
        }
        let pair = DJIPairing.pair(identity: "284ae5b8d76b3375a04a6417ad71bea3")
        XCTAssertEqual(pair.payload, body("553304c2020700a0400745203238346165356238643736623333373561303461363431376164373162656133046f736d6f8c02"))
    }

    func testWiFiNameAndPassword() {
        func reply(_ id: UInt8, _ p: [UInt8]) -> Duml.Frame { .init(from: 7, to: 2, seq: 1, flags: 0xC0, set: 7, id: id, payload: p) }
        XCTAssertEqual(DJIPairing.event(reply(0x45, [0, 1])), .paired)
        XCTAssertEqual(DJIPairing.event(reply(0x45, [0, 2])), .askingOnScreen)
        XCTAssertEqual(DJIPairing.event(reply(0x07, [0, 4] + Array("Osmo".utf8))), .name("Osmo"))
        XCTAssertEqual(DJIPairing.event(reply(0x0E, [0, 3] + Array("abc".utf8))), .password("abc"))
        XCTAssertNil(DJIPairing.event(reply(0x0E, [0, 9, 1])))
        XCTAssertNil(DJIPairing.event(reply(0x0E, [1])))
        let q = Duml.Frame(from: 7, to: 2, seq: 9, set: 7, id: 0x46, payload: [1])
        XCTAssertEqual(DJIPairing.event(q), .paired)
        XCTAssertEqual(DJIPairing.answer(q), .init(from: 2, to: 7, seq: 9, flags: 0xC0, set: 7, id: 0x46, payload: [1]))
        XCTAssertNil(DJIPairing.answer(reply(0x46, [1])))
    }

    func testTheLogHasNoPassword() {
        let log = LinkLog()
        log.message("camera", set: 7, id: 7, [0, 4] + Array("Osmo".utf8))
        log.message("camera", set: 7, id: 7, [0, 4] + Array("Osmo".utf8))
        log.message("camera", set: 7, id: 0x0E, [0, 6] + Array("secret".utf8))
        XCTAssertEqual(log.text.split(separator: "\n").count, 2, "repeats are left out")
        XCTAssertTrue(log.text.contains(LinkLog.hex(Array("Osmo".utf8))))
        XCTAssertFalse(log.text.contains(LinkLog.hex(Array("secret".utf8))))
    }

    func testClipsOfARealAction6() throws {
        let card = CameraClip.parse(cardList, store: .card), inside = CameraClip.parse(builtInList, store: .builtIn)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: card.map { ($0.bytes, $0.ending) }), [127_391_571: "MP4", 42_051_246: "MP4"])
        XCTAssertEqual(inside.map(\.bytes), [39_513_171])
        for c in card + inside {
            XCTAssertNotNil(c.started)
            XCTAssertGreaterThan(c.seconds, 0)
            XCTAssertLessThan(c.seconds, 60)
        }
        let u = try XCTUnwrap(inside[0].url(proxy: true)?.absoluteString)
        XCTAssertTrue(u.hasPrefix("http://192.168.2.1/v2?storage=1&path=DCIM/DJI_001/DJI_"), u)
        XCTAssertTrue(u.hasSuffix(".LRF"), u)
        // Cut anywhere, it must not crash.
        for n in 0..<cardList.count { _ = CameraClip.parse(Array(cardList[..<n]), store: .card) }
    }

    func testMatchingAClipToItsRun() {
        func clip(_ name: String, _ s: Int) -> CameraClip {
            .init(store: .card, path: "DCIM/DJI_001/\(name)", ending: "MP4", seconds: s, bytes: 1)
        }
        let a = clip("DJI_20261229101500_0001_D", 58), b = clip("DJI_20261229102500_0002_D", 59), c = clip("DJI_20261229102700_0003_D", 7)
        let t = b.started!.timeIntervalSince1970
        XCTAssertEqual(CameraClip.match([a, b, c], started: t - 3, seconds: 60, taken: [], newest: false), b)
        // Camera clock an hour off: only the newest clip, right after the run, is safe.
        XCTAssertNil(CameraClip.match([a, b], started: t + 3600, seconds: 60, taken: [], newest: false))
        XCTAssertEqual(CameraClip.match([a, b], started: t + 3600, seconds: 60, taken: [], newest: true), b)
        XCTAssertNil(CameraClip.match([a, b, c], started: t + 3600, seconds: 60, taken: [], newest: true))
        XCTAssertNil(CameraClip.match([a, b], started: t + 3600, seconds: 60, taken: [b.name], newest: true))
    }

    func testWholeConversationWithACamera() async throws {
        for trouble in FakeCamera.Trouble.allCases {
            let cam = FakeCamera(trouble), files = CameraFiles(pipe: cam)
            try await files.open()
            try await files.enterPlayback()
            XCTAssertTrue(files.playback, "\(trouble)")
            let card = try await files.clips(.card), inside = try await files.clips(.builtIn)
            XCTAssertEqual(card.count, 2, "\(trouble)")
            XCTAssertEqual(inside.count, trouble == .noBuiltIn ? 0 : 1, "\(trouble)")
            let hold = Task { await files.hold() }
            try await Task.sleep(nanoseconds: 20_000_000)
            hold.cancel()
            await hold.value
            await files.leave()
            XCTAssertFalse(cam.playback, "\(trouble)")
            XCTAssertEqual(cam.complaints, [], "\(trouble)")
        }
    }

    func testSilentCameraGivesUp() async {
        let cam = FakeCamera(.none)
        cam.dead = true
        do { try await CameraFiles(pipe: cam).open(attempts: 3); XCTFail() } catch { XCTAssertEqual(error as? CameraLinkError, .noAnswer) }
    }
}

/// Answers like Osmosis' notes say a camera does, and complains where they say it would go silent.
private final class FakeCamera: DatagramPipe, @unchecked Sendable {
    enum Trouble: CaseIterable { case none, stale, lostPiece, slowCard, stateFirst, noBuiltIn }
    let trouble: Trouble
    var dead = false, playback = false
    var complaints: [String] = []
    private var out: [[UInt8]] = [], session: [UInt8] = [], base: [UInt8] = [], lastSeq = -1
    private var hellos = 0, asks = 0, open: UInt8?, waiting: [UInt8]?

    init(_ t: Trouble) { trouble = t }

    private func packet(_ type: UInt8, _ body: [UInt8]) {
        let b = Duml.le16(0x8000 | (8 + body.count)) + session + [0, 0, type]
        out.append(b + [b.reduce(0, ^)] + body)
    }
    private func say(_ set: UInt8, _ id: UInt8, _ p: [UInt8]) {
        packet(1, base + [UInt8](repeating: 0, count: 10) + Duml.encode(.init(from: 1, to: 2, seq: 1, flags: 0, set: set, id: id, payload: p)))
    }
    private func list(_ counter: UInt8, _ bytes: [UInt8]) {
        let chunks = stride(from: 0, to: bytes.count, by: 200).map { Array(bytes[$0..<min(bytes.count, $0 + 200)]) }
        say(0, 0x27, [0x4A, 4, 0, 0, counter, 0, 0, 0, 0, 0])
        for (i, c) in chunks.enumerated() where !(trouble == .lostPiece && asks == 1 && i == 0) {
            say(0, 0x27, [0x4A, 1, UInt8(c.count), i == chunks.count - 1 ? 0x10 : 0, counter, 0, UInt8(i), 0, 0, 0] + c)
        }
        say(0, 0x27, [0x4A, 3, 0, 0, counter, 0, 0, 0, 0, 0])
    }

    func send(_ b: [UInt8]) async {
        guard !dead else { return }
        XCTAssertEqual(b[0..<7].reduce(0, ^), b[7])
        XCTAssertEqual((Int(b[0]) | Int(b[1]) << 8) & 0x3FFF, b.count)
        if b[6] == 0 {
            hellos += 1
            session = Array(b[2..<4])
            base = trouble == .stale && hellos == 1 ? [0x11, 0x22] : Array(b[8..<10])
            XCTAssertEqual(b.count, 48)
            packet(0, [0])
            packet(1, base + [UInt8](repeating: 0, count: 24))
            lastSeq = -1
            return
        }
        guard b[6] == 5 else { return }
        let ack = Int(b[8]) | Int(b[9]) << 8, own = Int(b[10]) | Int(b[11]) << 8
        if (own - ack) & 0xFFFF != 8 { complaints.append("ack \(ack) for \(own)") }
        if lastSeq >= 0, own != (lastSeq + 8) & 0xFFFF { complaints.append("jump from \(lastSeq) to \(own)") }
        lastSeq = own
        let f = Duml.scan(b)[0]
        switch (f.set, f.id) {
        case (2, 0x0C):
            playback = f.payload[3] == 1
            say(2, 0x0C, [0])
            say(2, 0x80, [0, 0, 0, playback ? 0x40 : 0] + [UInt8](repeating: 0, count: 12))
        case (0, 0x26) where f.payload[1] == 0:
            asks += 1
            if !playback { complaints.append("list outside playback") }
            if open != nil { complaints.append("list before release") }
            let c = f.payload[4], inside = f.payload[13] == 0x40
            open = c
            if inside, trouble == .noBuiltIn { return }
            if trouble == .slowCard, asks == 1 { say(0, 0x27, [0x4A, 4, 0, 0, c, 0, 0, 0, 0, 0]); return }
            if trouble == .stateFirst { waiting = inside ? builtInList : cardList; say(0, 0x27, [0x4A, 3, 0, 0, c, 0, 0, 0, 0, 0]); return }
            list(c, inside ? builtInList : cardList)
        case (0, 0x26) where f.payload[1] == 2:
            if let w = waiting { waiting = nil; list(f.payload[4], w) }
        case (0, 0x26) where f.payload[1] == 4:
            if f.payload[4] != open { complaints.append("release of \(f.payload[4])") }
            open = nil
        default: break
        }
    }
    func receive(ms: Int) async -> [[UInt8]] { defer { out = [] }; try? await Task.sleep(nanoseconds: 200_000); return out }
}
