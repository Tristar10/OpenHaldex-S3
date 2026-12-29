import Foundation

/// Commands and answers from "Dragy BLE Open Protocol Documentation v0.1"
/// (Dragy, 2026-04-21), for the DRGLT. Service FD00: write FD01, notify FD02,
/// battery in the second byte of FD04. The data itself is u-blox UBX.
enum Dragy {
    private static let performanceItems: [UInt8] = [
        0x01, 0x00, 0xA4, 0x40, 0x00, 0xB0, 0x71, 0x0B, 0x03, 0x00, 0xA4, 0x40, 0x00, 0xB0, 0x71, 0x0B,
        0x05, 0x00, 0xA4, 0x40, 0x00, 0xB0, 0x71, 0x0B, 0x0A, 0x00, 0xA4, 0x40, 0x00, 0xD8, 0xB8, 0x05,
    ]

    /// 3.1.1: is the receiver in performance mode? 25 Hz and four satellite systems
    /// need it. This app never switches it on (3.1.2): that is message 06 41, which
    /// writes one-time programmable memory on u-blox M10 chips (MAX-M10S integration
    /// manual, 2.1.1.2) and can't be undone. Dragy's own app takes care of it.
    static let askPerformance = frame(0x06, 0x8B, [0, 4, 0, 0, 0x01, 0, 0xA4, 0x40, 0x03, 0, 0xA4, 0x40,
                                                   0x05, 0, 0xA4, 0x40, 0x0A, 0, 0xA4, 0x40])
    /// 3.2: GPS, Galileo, BeiDou B1C and GLONASS. Needed after every connection.
    static let fourSystems = frame(0x06, 0x8A, [0, 3, 0, 0, 0x1F, 0, 0x31, 0x10, 1, 0x21, 0, 0x31, 0x10, 1,
                                                0x0D, 0, 0x31, 0x10, 0, 0x0F, 0, 0x31, 0x10, 1,
                                                0x22, 0, 0x31, 0x10, 1, 0x25, 0, 0x31, 0x10, 1])
    /// 3.3.
    static let askRate = frame(0x06, 0x8B, [0, 0, 0, 0, 0x01, 0, 0x21, 0x30])
    static let rate25 = frame(0x06, 0x8A, [0, 3, 0, 0, 0x01, 0, 0x21, 0x30, 40, 0])

    enum Reply: Equatable {
        case performance(Bool)
        case rate(Int)
    }
    static func reply(_ f: UBXStream.Frame) -> Reply? {
        guard f.cls == 0x06, f.id == 0x8B, f.payload.count > 8 else { return nil }
        if f.payload[1] == 4 { return .performance(Array(f.payload[4...]) == performanceItems) }
        guard f.payload.count == 10, Array(f.payload[4..<8]) == [0x01, 0, 0x21, 0x30] else { return nil }
        let ms = Int(f.payload[8]) | Int(f.payload[9]) << 8
        return ms > 0 ? .rate(1000 / ms) : nil
    }

    static func frame(_ cls: UInt8, _ id: UInt8, _ payload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [cls, id, UInt8(payload.count & 0xFF), UInt8(payload.count >> 8)]
        out += payload
        var a: UInt8 = 0, b: UInt8 = 0
        for x in out { a &+= x; b &+= a }
        return [0xB5, 0x62] + out + [a, b]
    }
}
