import Foundation

/// What was said between the phone, the Dragy and the camera, to share when something
/// doesn't work. Holds no positions and no Wi-Fi password.
final class LinkLog: @unchecked Sendable {
    static let shared = LinkLog()
    private let lock = NSLock()
    private var lines: [String] = []
    private var seen: [String: [UInt8]] = [:]
    /// A session's log gets the events too, without the raw messages. Called on any thread.
    private var tap: (@Sendable (Double, String) -> Void)?

    func forward(_ to: (@Sendable (Double, String) -> Void)?) { lock.lock(); tap = to; lock.unlock() }

    func add(_ who: String, _ what: String) { add(who, what, event: true) }
    private func add(_ who: String, _ what: String, event: Bool) {
        let t = Date().timeIntervalSince1970
        let day = Int(t) % 86_400
        let line = String(format: "%02d:%02d:%06.3f UTC  %@  %@", day / 3600, day / 60 % 60, t.truncatingRemainder(dividingBy: 60), who, what)
        lock.lock()
        lines.append(line)
        if lines.count > 4000 { lines.removeFirst(1000) }
        let tap = event ? tap : nil
        lock.unlock()
        tap?(t, "\(who): \(what)")
    }
    /// A message from a device, only if it differs from the last one of its kind.
    func message(_ who: String, set: UInt8, id: UInt8, _ payload: [UInt8]) {
        let kind = String(format: "%@ %02X/%02X", who, set, id)
        lock.lock()
        let same = seen[kind] == payload
        seen[kind] = payload
        lock.unlock()
        guard !same else { return }
        // 07/0E is the answer with the Wi-Fi password.
        add(who, String(format: "<- %02X/%02X ", set, id) + (set == 7 && id == 0x0E ? "(\(payload.count) bytes, not logged)" : Self.hex(payload)), event: false)
    }
    static func hex(_ b: [UInt8], most: Int = 96) -> String {
        b.prefix(most).map { String(format: "%02x", $0) }.joined() + (b.count > most ? "… (\(b.count) bytes)" : "")
    }
    func clear() {
        lock.lock()
        lines = []
        seen = [:]
        lock.unlock()
    }
    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n") + "\n"
    }
}
