import Foundation

/// One GPS sample. `time` is the receiver's own UTC clock, not the moment
/// Bluetooth delivered it: packets arrive late and in bunches.
struct GPSFix: Codable, Equatable {
    var time: Double        // seconds since 1970
    var lat: Double
    var lon: Double
    var speed: Double       // m/s
    var heading: Double     // degrees, clockwise from north
    var hAcc: Double        // m
    var sats: Int
    var good: Bool          // 3D fix the receiver itself calls valid
}

func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    return era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
}

struct LittleEndian {
    let b: [UInt8]
    func u8(_ i: Int) -> Int { Int(b[i]) }
    func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    func i32(_ i: Int) -> Int {
        Int(Int32(bitPattern: UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24))
    }
    func u32(_ i: Int) -> Int {
        Int(UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24)
    }
}

/// Cuts the u-blox UBX byte stream into frames. A Bluetooth notification can hold
/// part of a frame or several.
struct UBXStream {
    struct Frame { let cls: UInt8; let id: UInt8; let payload: [UInt8] }
    private var buf: [UInt8] = []
    private(set) var badFrames = 0

    mutating func push(_ data: [UInt8]) -> [Frame] {
        buf += data
        var out: [Frame] = [], i = 0
        while i + 1 < buf.count {
            guard buf[i] == 0xB5, buf[i + 1] == 0x62 else { i += 1; continue }
            guard i + 6 <= buf.count else { break }
            let n = Int(buf[i + 4]) | Int(buf[i + 5]) << 8
            guard n <= 1024 else { badFrames += 1; i += 2; continue }
            guard i + 8 + n <= buf.count else { break }
            var a: UInt8 = 0, b: UInt8 = 0
            for k in (i + 2)..<(i + 6 + n) { a &+= buf[k]; b &+= a }
            if a == buf[i + 6 + n], b == buf[i + 7 + n] {
                out.append(Frame(cls: buf[i + 2], id: buf[i + 3], payload: Array(buf[(i + 6)..<(i + 6 + n)])))
                i += 8 + n
            } else {
                badFrames += 1
                i += 2
            }
        }
        buf.removeFirst(min(i, buf.count))
        return out
    }
}

extension GPSFix {
    /// u-blox NAV-PVT (01 07, 92 bytes), layout from the M10 interface description 3.15.11.
    init?(_ f: UBXStream.Frame) {
        guard f.cls == 0x01, f.id == 0x07, f.payload.count == 92 else { return nil }
        let p = LittleEndian(b: f.payload)
        guard let t = Self.utc(p) else { return nil }
        time = t
        lon = Double(p.i32(24)) / 1e7
        lat = Double(p.i32(28)) / 1e7
        hAcc = Double(p.u32(40)) / 1000
        speed = Double(p.i32(60)) / 1000
        heading = Double(p.i32(64)) / 1e5
        sats = p.u8(23)
        // 3D fix, inside the receiver's own accuracy limits, position not flagged invalid.
        good = p.u8(20) == 3 && p.u8(21) & 1 == 1 && p.u8(78) & 1 == 0
    }

    /// Whole seconds from the calendar fields, the fraction from the time of week.
    /// The calendar is rounded, so near a full second it can already show the next one.
    private static func utc(_ p: LittleEndian) -> Double? {
        let year = p.u16(4), month = p.u8(6), day = p.u8(7)
        guard year >= 2020, (1...12).contains(month), (1...31).contains(day) else { return nil }
        let whole = Double(daysFromCivil(year, month, day) * 86400 + p.u8(8) * 3600 + p.u8(9) * 60 + p.u8(10))
        let frac = Double(p.u32(0) % 1000) / 1000
        let nano = Double(p.i32(16)) / 1e9
        // Pick the candidate next to the nanosecond field when the receiver fills it.
        guard abs(nano) > 1e-9 else { return whole + frac }
        let exact = whole + nano
        return [whole - 1 + frac, whole + frac, whole + 1 + frac].min { abs($0 - exact) < abs($1 - exact) }
    }
}
