import Foundation

/// The car's values at one moment, from TT-Engine's 0xFFFF0001-0006 packets
/// (layouts: docs/RACECHRONO_BLE.md and the mqbtelemetryreader README).
enum CarChannel: String, CaseIterable, Codable {
    case speed, rpm, throttle, lockTarget, lock, mode
    case steer, brake, clutchTemp, gear, abs, esp, eds, reverse
    case wheelFL, wheelFR, wheelRL, wheelRR
    case coolant, oil, intake, gearboxTemp, oilPressure, gearboxTorque
    case torque, boost, manifold, selector, timing, knock, knock1, knock2, knock3, knock4
}

struct CarPacket: Equatable {
    static let pids: [UInt32] = [0xFFFF0001, 0xFFFF0002, 0xFFFF0003, 0xFFFF0004, 0xFFFF0005, 0xFFFF0006]

    var pid: UInt32
    var values: [CarChannel: Double]
    /// As received, for the log.
    var data: [UInt8]

    /// Notification: PID little-endian, then up to 8 data bytes (big-endian values).
    init?(notification d: [UInt8]) {
        guard d.count == 12 else { return nil }
        pid = UInt32(d[0]) | UInt32(d[1]) << 8 | UInt32(d[2]) << 16 | UInt32(d[3]) << 24
        let b = Array(d[4...])
        data = b
        func u(_ i: Int) -> Double { Double(UInt16(b[i]) << 8 | UInt16(b[i + 1])) }
        func s(_ i: Int) -> Int16 { Int16(bitPattern: UInt16(b[i]) << 8 | UInt16(b[i + 1])) }
        var v: [CarChannel: Double] = [:]
        switch pid {
        case 0xFFFF0001:
            v[.speed] = u(0) / 100
            v[.rpm] = u(2)
            v[.throttle] = Double(b[4]) * 100 / 255
            v[.lockTarget] = Double(b[5])
            v[.lock] = Double(b[6])
            v[.mode] = Double(b[7])
        case 0xFFFF0002:
            v[.steer] = Double(s(0)) / 10
            v[.brake] = Double(s(2)) / 10
            if s(4) != 0x7FFF { v[.clutchTemp] = Double(s(4)) }
            v[.gear] = Double(b[6])
            v[.abs] = Double(b[7] & 1)
            v[.esp] = Double(b[7] >> 1 & 1)
            v[.eds] = Double(b[7] >> 2 & 1)
            v[.reverse] = Double(b[7] >> 3 & 1)
        case 0xFFFF0003:
            v[.wheelFL] = u(0) / 100; v[.wheelFR] = u(2) / 100
            v[.wheelRL] = u(4) / 100; v[.wheelRR] = u(6) / 100
        case 0xFFFF0004:
            for (i, c) in [CarChannel.coolant, .oil, .intake, .gearboxTemp].enumerated() where b[i] != 0 {
                v[c] = Double(b[i]) - 40
            }
            // Byte 4 is the boost again, in coarser steps and without vacuum.
            v[.oilPressure] = Double(b[5]) / 10
            v[.gearboxTorque] = Double(s(6))
        case 0xFFFF0005:
            // Bit 1: the board's own values are fresh. Without it these are zeros.
            guard b[7] & 0x02 != 0 else { break }
            v[.torque] = Double(s(0))
            v[.boost] = Double(s(2)) / 1000
            v[.manifold] = u(4)
            v[.selector] = Double(b[7] >> 4)
        case 0xFFFF0006:
            if b[7] & 1 != 0, s(0) != 0x7FFF { v[.timing] = Double(s(0)) / 100 }
            for (i, c) in [CarChannel.knock1, .knock2, .knock3, .knock4, .knock].enumerated() where b[2 + i] != 0x7F {
                v[c] = Double(Int8(bitPattern: b[2 + i])) / 10
            }
        default:
            return nil
        }
        values = v
    }

    /// "Send me this PID": the only filter command this app ever writes. The
    /// filter list is shared by everyone connected to the board, so clearing it
    /// would cut off RaceChrono while both run side by side.
    static func allow(_ pid: UInt32, everyMs ms: UInt16) -> [UInt8] {
        [2, UInt8(ms >> 8), UInt8(ms & 0xFF),
         UInt8(pid >> 24), UInt8(pid >> 16 & 0xFF), UInt8(pid >> 8 & 0xFF), UInt8(pid & 0xFF)]
    }
}

/// Maps the phone's clock onto GPS time. Bluetooth can only make a packet late,
/// never early, so the smallest (arrival - GPS time) seen lately is the best
/// estimate of the clock difference.
struct ClockSync {
    private var recent: [(at: Double, diff: Double)] = []
    private(set) var offset: Double?
    private let window = 30.0

    mutating func fix(gpsTime: Double, arrival: Double) {
        recent.append((arrival, arrival - gpsTime))
        recent.removeAll { $0.at < arrival - window }
        offset = recent.map(\.diff).min()
    }
    func gpsTime(arrival: Double) -> Double? { offset.map { arrival - $0 } }
}
