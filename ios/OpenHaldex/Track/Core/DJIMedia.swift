import Foundation

// Getting clips off an Osmo. DJI doesn't document this part. The protocol is
// the one written down and tested by Osmosis (github.com/KonradIT/osmosis, MIT,
// MEDIA_PROTOCOL.md), which lists the Action 6 as verified on real hardware.

/// DJI's internal message format, used over Bluetooth and over the camera's Wi-Fi.
enum Duml {
    struct Frame: Equatable {
        /// Who it is for: (id << 5) | type. The app itself is 0x02.
        var from: UInt8 = 0x02, to: UInt8
        var seq: UInt16
        /// 0x40 asks for an answer, 0x80 and up is an answer.
        var flags: UInt8 = 0x40
        var set: UInt8, id: UInt8
        var payload: [UInt8] = []
        var isRequest: Bool { flags == 0x40 }
    }

    static func crc8(_ d: ArraySlice<UInt8>) -> UInt8 {
        d.reduce(UInt8(0x77)) { c, b in
            var c = c ^ b
            for _ in 0..<8 { c = c & 1 != 0 ? c >> 1 ^ 0x8C : c >> 1 }
            return c
        }
    }
    static func crc16(_ d: ArraySlice<UInt8>) -> UInt16 {
        d.reduce(UInt16(0x3692)) { c, b in
            var c = c ^ UInt16(b)
            for _ in 0..<8 { c = c & 1 != 0 ? c >> 1 ^ 0x8408 : c >> 1 }
            return c
        }
    }
    static func le16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)] }
    static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }

    static func encode(_ f: Frame) -> [UInt8] {
        let n = 13 + f.payload.count
        var b: [UInt8] = [0x55, UInt8(n & 0xFF), UInt8(n >> 8 & 3) | 0x04]
        b.append(crc8(b[...]))
        b += [f.from, f.to]
        b += le16(Int(f.seq))
        b += [f.flags, f.set, f.id]
        b += f.payload
        b += le16(Int(crc16(b[...])))
        return b
    }

    /// Every intact message in a packet.
    static func scan(_ b: [UInt8]) -> [Frame] {
        var out: [Frame] = [], i = 0
        while i + 13 <= b.count {
            let n = (Int(b[i + 1]) | Int(b[i + 2]) << 8) & 0x3FF
            guard b[i] == 0x55, b[i + 2] >> 2 == 1, n >= 13, i + n <= b.count, crc8(b[i..<(i + 3)]) == b[i + 3],
                  le16(Int(crc16(b[i..<(i + n - 2)]))) == Array(b[(i + n - 2)..<(i + n)]) else { i += 1; continue }
            out.append(Frame(from: b[i + 4], to: b[i + 5], seq: UInt16(b[i + 6]) | UInt16(b[i + 7]) << 8, flags: b[i + 8],
                             set: b[i + 9], id: b[i + 10], payload: Array(b[(i + 11)..<(i + n - 2)])))
            i += n
        }
        return out
    }
}

/// The Bluetooth half: ask the camera for its Wi-Fi name and password.
enum DJIPairing {
    private static func text(_ s: String) -> [UInt8] { [UInt8(s.utf8.count)] + Array(s.utf8) }

    /// First thing to send, before pairing.
    static let open = Duml.Frame(to: 0xF0, seq: 0x802B, set: 0x00, id: 0x2B, payload: [4, 0])
    /// Every second while connected, or the camera hangs up.
    static let keepAlive = Duml.Frame(to: 0xF0, seq: 0x802B, set: 0x00, id: 0x2B, payload: [1, 1])
    /// The camera asks once on its screen for each new identity (32 characters).
    static func pair(identity: String) -> Duml.Frame {
        Duml.Frame(to: 0x07, seq: 0x8092, set: 0x07, id: 0x45, payload: text(identity) + text("osmo"))
    }
    /// Starts the camera's Wi-Fi.
    static let wake = Duml.Frame(to: 0x1C, seq: 0x8053, set: 0x53, id: 0x10, payload: [0, 0, 0, 0])
    static let askName = Duml.Frame(to: 0x07, seq: 0x8007, set: 0x07, id: 0x07)
    static let askPassword = Duml.Frame(to: 0x07, seq: 0x800E, set: 0x07, id: 0x0E)

    enum Event: Equatable { case paired, askingOnScreen, name(String), password(String) }
    static func event(_ f: Duml.Frame) -> Event? {
        guard f.set == 0x07 else { return nil }
        let p = f.payload
        func string() -> String? {
            guard p.count >= 2, p[0] == 0, p[1] > 0, p.count >= 2 + Int(p[1]) else { return nil }
            return String(decoding: p[2..<(2 + Int(p[1]))], as: UTF8.self)
        }
        switch f.id {
        case 0x45 where p.count >= 2: return p[1] == 1 ? .paired : p[1] == 2 ? .askingOnScreen : nil
        case 0x46: return .paired
        case 0x07: return string().map { .name($0) }
        case 0x0E: return string().map { .password($0) }
        default: return nil
        }
    }

    /// The camera asks things too, and hangs up if it gets no answer.
    static func answer(_ f: Duml.Frame) -> Duml.Frame? {
        guard f.isRequest else { return nil }
        return Duml.Frame(from: f.to, to: f.from, seq: f.seq, flags: 0xC0, set: f.set, id: f.id,
                          payload: f.set == 0 && f.id == 0x81 ? appInfo : f.payload)
    }
    /// "APP" and a few flags in 62 bytes.
    static let appInfo: [UInt8] = {
        var p = [UInt8](repeating: 0, count: 62)
        p.replaceSubrange(1..<4, with: Array("APP".utf8))
        p[41] = 2
        p[50] = 2
        p[51] = 8
        return p
    }()
}

/// Packet layer of the camera's UDP link (port 9004): session number, sequence
/// numbers and window acknowledgements. No sockets in here.
struct Datalink {
    static let host = "192.168.2.1", port: UInt16 = 9004, pokePort: UInt16 = 7001

    let session: UInt16, base: UInt16
    private(set) var seq: UInt16 = 0
    private(set) var channel: UInt16
    private var video: UInt16 = 0, download: UInt16 = 0
    private var message: UInt16 = 0xA000
    private var counter: UInt8 = 0

    init(session: UInt16 = .random(in: 0x1000...0xFFF0), base: UInt16 = .random(in: 0x1000...0xF000) & 0xFFF8) {
        self.session = session
        self.base = base
        channel = base
    }

    private func header(_ type: UInt8, _ count: Int, seq: UInt16) -> [UInt8] {
        let b = Duml.le16(0x8000 | (8 + count)) + Duml.le16(Int(session)) + Duml.le16(Int(seq)) + [type]
        return b + [b.reduce(0, ^)]
    }

    mutating func hello() -> [UInt8] {
        let p: [UInt8] = Duml.le16(Int(base)) + [
            0x64, 0x00, 0x64, 0x00, 0xC0, 0x05, 0x14, 0x00, 0x00, 0x64, 0x00, 0x00, 0x01, 0x90, 0x01, 0xC0, 0x05, 0x14, 0x00,
            0x00, 0x64, 0x00, 0x14, 0x00, 0x64, 0x00, 0xC0, 0x05, 0x14, 0x00, 0x00, 0x64, 0x00, 0x01, 0x01, 0x04, 0x01, 0x02,
        ]
        defer { seq &+= 8 }
        return header(0, p.count, seq: seq) + p
    }

    /// Our numbering starts right after the camera's channel.
    mutating func ready() { seq = channel &+ 8 }

    /// The camera still counts for an earlier connection and will ignore every command.
    var isStale: Bool { channel != base }

    mutating func command(_ set: UInt8, _ id: UInt8, _ payload: [UInt8], to: UInt8, flags: UInt8 = 0x40) -> [UInt8] {
        counter &+= 1
        let route = Duml.le16(Int(seq &- 8)) + Duml.le16(Int(seq)) + [0, 0, 0, 0, counter, 1, 0, 0]
        let body = route + Duml.encode(.init(to: to, seq: message, flags: flags, set: set, id: id, payload: payload))
        message &+= 1
        defer { seq &+= 8 }
        return header(5, body.count, seq: seq) + body
    }

    /// "Got it, keep sending": without this the camera stops in the middle of a list.
    func ack() -> [UInt8] {
        var p: [UInt8] = []
        for window in [video, download, base] {
            let end = Duml.le16(Int(window))
            p += end
            p += end
            p += [0, 0, 0, 0]
        }
        p += [0, 0]
        return header(4, p.count, seq: 0) + p
    }

    /// Notes the camera's numbering. False if the packet isn't from this session.
    mutating func received(_ b: [UInt8]) -> Bool {
        guard b.count >= 8, (Int(b[0]) | Int(b[1]) << 8) & 0x3FFF == b.count, Duml.le16(Int(session)) == Array(b[2..<4]),
              b[0..<7].reduce(0, ^) == b[7] else { return false }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        if b.count >= 10, u16(8) != 0 { channel = u16(8) }
        if b.count == 34, b[6] == 1 { video = u16(10); download = u16(18) }
        return true
    }
    static func isHello(_ b: [UInt8]) -> Bool { b.count >= 8 && b[6] == 0 }
}

/// A clip on the camera.
struct CameraClip: Equatable {
    enum Store: Int { case card = 0, builtIn = 1 }
    var store: Store
    /// "DCIM/DJI_001/DJI_20260817153012_0001_D", without the ending.
    var path: String
    var ending: String
    var seconds: Int
    var bytes: Int
    var name: String { String(path.split(separator: "/").last ?? "") }

    /// `proxy`: the small copy the camera records next to each clip.
    func url(proxy: Bool) -> URL? {
        URL(string: "http://\(Datalink.host)/v2?storage=\(store.rawValue)&path=\(path).\(proxy ? "LRF" : ending)")
    }
    /// The recording time in the file name, by the camera's own clock.
    var started: Date? {
        guard let s = name.split(separator: "_").first(where: { $0.count == 14 && $0.allSatisfy(\.isNumber) }) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss"
        return f.date(from: String(s))
    }

    /// The videos in a list as the camera sends it. Each record holds its path as
    /// a length-marked string, and its numbers at fixed places around a marker.
    static func parse(_ b: [UInt8], store: Store) -> [CameraClip] {
        var paths: [(at: Int, end: Int, path: String)] = [], i = 0
        while i + 6 < b.count {
            let n = Int(b[i + 1]) - 6
            if b[i] == 0x1A, b[i + 2] == 0, b[i + 3] == 0, b[i + 4] == 0, b[i + 5] == 1, n > 5, i + 6 + n <= b.count,
               b[(i + 6)..<(i + 11)].elementsEqual("DCIM/".utf8) {
                paths.append((i, i + 6 + n, String(decoding: b[(i + 6)..<(i + 6 + n)], as: UTF8.self)))
                i += 6 + n
            } else { i += 1 }
        }
        var out: [CameraClip] = []
        for (k, p) in paths.enumerated() {
            let lo = k > 0 ? paths[k - 1].end : 0, hi = k + 1 < paths.count ? paths[k + 1].at : b.count
            let marker: [UInt8] = [3, 0xFF, 0x19, 6]
            // Always ahead of the record's own path. Photos have a different one and are left out.
            guard let m = (lo..<max(lo, p.at - 4)).last(where: { b[$0..<($0 + 4)].elementsEqual(marker) }) else { continue }
            let t = m + 2
            guard t >= 14, !out.contains(where: { $0.path == p.path }) else { continue }
            func u32(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24 }
            var c = CameraClip(store: store, path: p.path, ending: "MP4", seconds: Int(b[t - 6]) | Int(b[t - 5]) << 8,
                               bytes: u32(t - 14))
            let name = Array((c.name + ".").utf8)
            for j in lo..<max(lo, hi - 2 - name.count) where b[j] == 0x0D && b[(j + 2)..<(j + 2 + name.count)].elementsEqual(name) {
                let end = min(hi, j + 2 + Int(b[j + 1])), from = j + 2 + name.count
                if from < end { c.ending = String(decoding: b[from..<end], as: UTF8.self).uppercased() }
                break
            }
            out.append(c)
        }
        return out
    }

    /// The clip of a run. The camera's clock may be off, so the length decides, and
    /// the name's time only breaks ties. `newest` allows a clip whose time is off
    /// altogether, right after its run, when it can only be the last one.
    static func match(_ clips: [CameraClip], started: Double, seconds: Double, taken: Set<String>, newest: Bool) -> CameraClip? {
        let fits = clips.filter { !taken.contains($0.name) && abs(Double($0.seconds) - seconds) <= 4 }
        func off(_ c: CameraClip) -> Double { c.started.map { abs($0.timeIntervalSince1970 - started) } ?? .infinity }
        if let best = fits.min(by: { off($0) < off($1) }), off(best) < 60 { return best }
        guard newest, let last = clips.max(by: { $0.name < $1.name }) else { return nil }
        return fits.first { $0 == last }
    }
}

/// One answer to "list your files", put together from its pieces.
struct ClipList {
    let counter: UInt8
    private var pieces: [Int: [UInt8]] = [:]
    private var last: Int?
    private(set) var opened = false, waiting = false

    init(counter: UInt8) { self.counter = counter }

    static func ask(_ counter: UInt8, _ store: CameraClip.Store) -> [UInt8] {
        var p: [UInt8] = [0x4A, 0, 0x2A, 0x10, counter, 0, 0, 0, 0, 0]
        p += Duml.le32(store == .card ? 1 : 0x4000_0001)
        // 45 files, full list, not only favourites, all kinds of video and photo.
        p += [0x2D, 0, 0x0D, 1, 0]
        p += [UInt8](repeating: 0xFF, count: 8)
        p += [0, 1]
        p += [UInt8](repeating: 0, count: 42 - p.count)
        return p
    }
    /// Closes an answer; the camera won't start the next one before.
    static func release(_ counter: UInt8) -> [UInt8] { [0x4A, 4, 0x0E, 0x10, counter, 0, 0, 0, 0, 0, 1, 0, 0, 0] }
    static func proceed(_ counter: UInt8) -> [UInt8] { [0x4A, 2, 0x0F, 0x10, counter] + [UInt8](repeating: 0, count: 10) }

    mutating func add(_ f: Duml.Frame) {
        let p = f.payload
        guard f.set == 0, f.id == 0x27, p.count >= 10, p[0] == 0x4A, p[4] == counter else { return }
        switch p[1] {
        case 1:
            let n = Int(p[6]) | Int(p[7]) << 8
            pieces[n] = Array(p[10...])
            if p[3] & 0x10 != 0 { last = n }
        case 3: waiting = true
        case 4: opened = true
        default: break
        }
    }
    var started: Bool { !pieces.isEmpty }
    /// The whole list, once every piece is there.
    var bytes: [UInt8]? {
        guard let last, pieces.count == last + 1 else { return nil }
        return (0...last).flatMap { pieces[$0] ?? [] }
    }
}

/// Packets to and from the camera.
protocol DatagramPipe: AnyObject, Sendable {
    func send(_ b: [UInt8]) async
    /// Whatever arrives within the time.
    func receive(ms: Int) async -> [[UInt8]]
}

enum CameraLinkError: Error, Equatable { case noAnswer, stale, noList }

/// The Wi-Fi half: open the link, switch the camera to playback, list its clips,
/// keep the link alive during a download, and hand the camera back.
final class CameraFiles: @unchecked Sendable {
    private var link = Datalink()
    private let pipe: DatagramPipe
    private var counter: UInt8 = 0
    private var beat = 0
    private(set) var playback = false

    init(pipe: DatagramPipe) { self.pipe = pipe }

    @discardableResult private func listen(_ ms: Int) async -> [Duml.Frame] {
        var out: [Duml.Frame] = []
        for p in await pipe.receive(ms: ms) where link.received(p) { out += Duml.scan(p) }
        for f in out where f.set == 2 && f.id == 0x80 && f.payload.count >= 4 { playback = f.payload[3] & 0x40 != 0 }
        await pipe.send(link.ack())
        return out
    }
    private func tell(_ set: UInt8, _ id: UInt8, _ payload: [UInt8], to: UInt8, flags: UInt8 = 0x40) async {
        await pipe.send(link.command(set, id, payload, to: to, flags: flags))
    }
    private func present() async {
        await tell(0, 0x88, [0x17, 0, 8, 0x23, 0x7B, 0x41, 0x50, 0x50, 0, 0, 0, 0, 0, 0, 2], to: 0x28)
    }

    /// Says hello until the camera answers. `fresh` gets a new number each time.
    func open(attempts: Int = 12) async throws {
        var stale = 0
        for _ in 0..<attempts {
            try Task.checkCancellation()
            await pipe.send(link.hello())
            let got = await pipe.receive(ms: 350).filter { link.received($0) }
            guard got.contains(where: Datalink.isHello) else { continue }
            LinkLog.shared.add("wifi", "the camera said hello")
            for _ in 0..<3 { await listen(300) }
            if link.isStale {
                // It clears by itself after a while; start over with new numbers.
                stale += 1
                LinkLog.shared.add("wifi", "still counting for an earlier connection")
                link = Datalink()
                _ = await pipe.receive(ms: 500 * stale)
                continue
            }
            link.ready()
            await tell(0, 0x81, DJIPairing.appInfo, to: 0x48, flags: 0x80)
            await listen(300)
            await present()
            await listen(300)
            await tell(3, 0xDA, [5, 0xFF, 0xFF, 0xFF, 0xFF], to: 0x03)
            await listen(300)
            return
        }
        throw stale > 0 ? CameraLinkError.stale : .noAnswer
    }

    /// The camera only lists its files completely in playback mode.
    func enterPlayback() async throws {
        for _ in 0..<3 where !playback {
            try Task.checkCancellation()
            await tell(2, 0x0C, [1, 1, 0, 1], to: 0x01)
            for _ in 0..<5 where !playback { await listen(200) }
        }
        LinkLog.shared.add("wifi", playback ? "playback mode" : "playback mode not confirmed")
        // The card isn't readable the moment playback starts.
        for _ in 0..<2 { await present(); await listen(850) }
    }

    /// The newest 45 files of a store. Empty if there is no card.
    func clips(_ store: CameraClip.Store) async throws -> [CameraClip] {
        var broken = false
        for _ in 0..<3 {
            try Task.checkCancellation()
            counter &+= 1
            var list = ClipList(counter: counter), proceeded = false, quiet = 0
            await tell(0, 0x26, ClipList.ask(counter, store), to: 0x01)
            for step in 0..<30 {
                let frames = await listen(200)
                let had = frames.contains { $0.set == 0 && $0.id == 0x27 }
                frames.forEach { list.add($0) }
                quiet = had ? 0 : quiet + 1
                if list.bytes != nil { break }
                if list.waiting, !list.started, !proceeded {
                    proceeded = true
                    await tell(0, 0x26, ClipList.proceed(counter), to: 0x01)
                }
                if step % 5 == 4 { await present() }
                if quiet >= (proceeded && !list.started ? 18 : 8) { break }
            }
            await tell(0, 0x26, ClipList.release(counter), to: 0x01)
            if let b = list.bytes {
                let clips = CameraClip.parse(b, store: store)
                LinkLog.shared.add("wifi", "\(store): list of \(b.count) bytes, \(clips.count) videos")
                if clips.isEmpty { LinkLog.shared.add("wifi", LinkLog.hex(b, most: 700)) }
                return clips
            }
            LinkLog.shared.add("wifi", "\(store): no full list (opened \(list.opened), waiting \(list.waiting), started \(list.started))")
            // Opened but empty: nothing there, or not readable yet. Ask again.
            broken = broken || list.started || list.waiting
            await present()
            await listen(800)
        }
        if broken { throw CameraLinkError.noList }
        return []
    }

    /// Keeps the camera's Wi-Fi and playback mode up until cancelled.
    func hold() async {
        while !Task.isCancelled {
            await listen(300)
            if beat % 3 == 0 { await present() }
            if beat % 33 == 32 { await tell(2, 0x0C, [1, 1, 0, 1], to: 0x01) }
            beat += 1
        }
    }

    /// Back to filming.
    func leave() async {
        // At least twice: a camera stuck in playback would miss the next run.
        for n in 1...4 {
            await tell(2, 0x0C, [1, 1, 0, 0], to: 0x01)
            await listen(200)
            if n > 1, !playback { return }
        }
    }
}
