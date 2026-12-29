import Foundation

/// DJI's R SDK, the protocol of their Bluetooth remotes. DJI documents it for the
/// Osmo Action 4, 5 Pro and 6 (github.com/dji-sdk/Osmo-GPS-Controller-Demo).
/// GATT service FFF0, notify FFF4, write FFF5.
enum DJIRemote {
    struct Frame: Equatable {
        var set: UInt8, id: UInt8, type: UInt8, seq: UInt16
        var payload: [UInt8]
        var isResponse: Bool { type & 0x20 != 0 }
    }
    /// Frame types: whether the sender wants an answer.
    static let noAnswer: UInt8 = 0x00, mayAnswer: UInt8 = 0x01, mustAnswer: UInt8 = 0x02, answer: UInt8 = 0x20

    private static func crc(_ d: ArraySlice<UInt8>, _ poly: UInt32) -> UInt32 {
        var c: UInt32 = 0x3AA3
        for b in d {
            c ^= UInt32(b)
            for _ in 0..<8 { c = c & 1 != 0 ? c >> 1 ^ poly : c >> 1 }
        }
        return c
    }
    private static func le(_ v: UInt32, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }

    static func encode(_ f: Frame) -> [UInt8] {
        let n = 14 + f.payload.count + 4
        var b: [UInt8] = [0xAA]
        b += le(UInt32(n) & 0x3FF, 2)
        b += [f.type, 0, 0, 0, 0]
        b += le(UInt32(f.seq), 2)
        b += le(crc(b[...], 0xA001), 2)
        b += [f.set, f.id]
        b += f.payload
        b += le(crc(b[...], 0xEDB88320), 4)
        return b
    }

    static func decode(_ b: [UInt8]) -> Frame? {
        guard b.count >= 18, b[0] == 0xAA, (Int(b[1]) | Int(b[2]) << 8) & 0x3FF == b.count,
              le(crc(b[0..<10], 0xA001), 2) == Array(b[10..<12]),
              le(crc(b[0..<(b.count - 4)], 0xEDB88320), 4) == Array(b[(b.count - 4)...]) else { return nil }
        return Frame(set: b[12], id: b[13], type: b[3], seq: UInt16(b[8]) | UInt16(b[9]) << 8,
                     payload: Array(b[14..<(b.count - 4)]))
    }

    /// "This is remote <mac>, may I connect?" The camera asks on its screen the
    /// first time and remembers the remote after that.
    static func connect(deviceId: UInt32, mac: [UInt8], code: UInt16, seq: UInt16) -> Frame {
        var p = [UInt8](repeating: 0, count: 33)
        p.replaceSubrange(0..<4, with: le(deviceId, 4))
        p[4] = UInt8(mac.count)
        p.replaceSubrange(5..<(5 + mac.count), with: mac)
        p.replaceSubrange(27..<29, with: le(UInt32(code), 2))
        return Frame(set: 0x00, id: 0x19, type: mustAnswer, seq: seq, payload: p)
    }

    enum Verdict { case approved, rejected }
    /// The camera's own request coming back after the person answered on its screen.
    static func verdict(_ f: Frame) -> Verdict? {
        guard f.set == 0, f.id == 0x19 else { return nil }
        if f.isResponse { return f.payload.count > 4 && f.payload[4] != 0 ? .rejected : nil }
        guard f.payload.count >= 29, f.payload[26] == 2 else { return nil }
        return f.payload[27] == 0 && f.payload[28] == 0 ? .approved : .rejected
    }
    static func acceptVerdict(deviceId: UInt32, seq: UInt16) -> Frame {
        Frame(set: 0x00, id: 0x19, type: answer, seq: seq, payload: le(deviceId, 4) + [0, 0, 0, 0, 0])
    }

    static func record(_ on: Bool, seq: UInt16) -> Frame {
        Frame(set: 0x1D, id: 0x03, type: mayAnswer, seq: seq, payload: [0, 0, 0xFF, 0x33, on ? 0 : 1, 0, 0, 0, 0])
    }
    /// Sleep is what a long press on the camera's power button does. DJI documents 0 for "normal"
    /// too, but wakes a sleeping camera with a broadcast, which an iPhone can't send.
    static func power(asleep: Bool, seq: UInt16) -> Frame {
        Frame(set: 0x00, id: 0x1A, type: mustAnswer, seq: seq, payload: [asleep ? 3 : 0])
    }
    /// To normal video. The reserved bytes are the ones in DJI's example.
    static func videoMode(seq: UInt16) -> Frame {
        Frame(set: 0x1D, id: 0x04, type: mayAnswer, seq: seq, payload: [0, 0, 0x33, 0xFF, 1, 1, 0x47, 0x39, 0x36])
    }
    /// One short press of the remote's QS button, which changes the mode of a camera that is awake.
    static func pressQS(seq: UInt16) -> Frame {
        Frame(set: 0x00, id: 0x11, type: mayAnswer, seq: seq, payload: [2, 1, 0, 0])
    }
    /// Status now and on every change.
    static func subscribe(seq: UInt16) -> Frame {
        Frame(set: 0x1D, id: 0x05, type: noAnswer, seq: seq, payload: [3, 20, 0, 0, 0, 0])
    }

    struct Status: Equatable {
        var recording: Bool
        var battery: Int
        var freeMB: Int
        var remainSeconds: Int
        var tooHot: Bool
        var asleep: Bool
        /// 1 is video.
        var mode = 1
        /// Photo, timelapse or hyperlapse: "record" would not film a run.
        var cantFilm: Bool { [0x02, 0x05, 0x0A].contains(mode) }
    }
    static func status(_ f: Frame) -> Status? {
        guard f.set == 0x1D, f.id == 0x02, f.payload.count >= 38 else { return nil }
        let p = LittleEndian(b: f.payload)
        // Status 3 is "photo or recording", 5 is pre-recording. Mode 5 is photo.
        return Status(recording: (p.u8(1) == 3 || p.u8(1) == 5) && p.u8(0) != 5, battery: p.u8(37), freeMB: p.u32(15),
                      remainSeconds: p.u32(23), tooHot: p.u8(30) >= 2, asleep: p.u8(28) == 3, mode: p.u8(0))
    }
    /// The newer status: mode and settings as text ("VIDEO", "4K60"). Reported to be
    /// all an Action 6 sends, so on it the record command's answer is the only proof.
    static func modeText(_ f: Frame) -> String? {
        let p = f.payload
        guard f.set == 0x1D, f.id == 0x06, p.count >= 46, p[0] == 1, p[23] == 2 else { return nil }
        func text(_ at: Int, _ n: UInt8) -> String {
            String(decoding: p[at..<(at + min(21, Int(n)))].prefix { $0 != 0 }, as: UTF8.self)
        }
        return [text(2, p[1]), text(25, p[24])].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// DJI's company id in the advertisement, as DJI's demo checks it.
    static func isCamera(manufacturer d: [UInt8]) -> Bool { d.count >= 5 && d[0] == 0xAA && d[1] == 0x08 && d[4] == 0xFA }
}
