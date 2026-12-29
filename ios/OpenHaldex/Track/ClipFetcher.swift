import CoreBluetooth
import Foundation
import Network
import NetworkExtension
import UIKit

/// Gets run videos off the Osmo, first the small copies (.LRF, 720p) to look at right
/// away, then the full files: Bluetooth for the
/// camera's Wi-Fi name and password, then its Wi-Fi for the files. See DJIMedia.
///
/// The app may join the Wi-Fi by itself only with Apple's Hotspot Configuration
/// entitlement, which needs a paid developer team. Without it the person joins once in
/// Settings, and iOS remembers the network.
@MainActor
final class ClipFetcher: ObservableObject {
    struct Want {
        var run: String
        var started: Double, seconds: Double
        /// Nothing was filmed after it, so the newest clip can only be this one.
        var newest: Bool
        /// The clip's name if it is known already, to get the full file instead of the small copy.
        var full: String?
        /// Also the full file, once all small copies are here.
        var thenFull = false
    }
    /// Whether the camera's Wi-Fi went off after the last download.
    enum WiFiEnd: Equatable { case unknown, waiting, off(after: Int), stillOn }
    enum Phase: Equatable {
        case idle, bluetooth, approve
        case join(name: String, password: String)
        case listing
        case downloading(Int, of: Int, full: Bool)
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle {
        didSet {
            guard phase != oldValue else { return }
            if case .join(let name, _) = phase { LinkLog.shared.add("clips", "waiting for the phone to join \(name)") }
            else { LinkLog.shared.add("clips", "\(phase)") }
        }
    }
    @Published private(set) var wifi = WiFiEnd.unknown
    @Published private(set) var progress: Double?
    /// How the last full file went, "412 MB in 14 s".
    @Published private(set) var fullSpeed: String?
    var busy: Bool { task != nil }
    /// It has worked before, so the phone knows the camera's Wi-Fi.
    var trusted: Bool { UserDefaults.standard.bool(forKey: "osmoClipsWorked") }

    private var task: Task<Void, Never>?
    private var background = UIBackgroundTaskIdentifier.invalid

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// `save` gets each file as it arrives, `done` always runs once at the end.
    func start(_ wants: [Want], taken: Set<String>, joinWithin: Double,
               save: @escaping (_ run: String, _ clip: String, _ file: URL, _ full: Bool) -> Void, done: @escaping () -> Void) {
        guard task == nil, !wants.isEmpty else { return }
        watch?.cancel()
        wifi = .unknown
        fullSpeed = nil
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.work(wants, taken: taken, joinWithin: joinWithin, save: save)
                self.phase = .idle
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = Task.isCancelled ? .idle : .failed(Self.words(error))
            }
            self.task = nil
            self.progress = nil
            self.watchWiFi()
            done()
        }
    }
    func cancel() { task?.cancel() }

    /// There is no known command that turns the camera's Wi-Fi off. It is up to the camera,
    /// once nothing talks to it any more: `work` has closed Bluetooth and both Wi-Fi links by
    /// now. An Action 5 does it by itself (Osmosis). This finds out what this one does.
    private func watchWiFi() {
        guard Self.onCameraWiFi() else { return }
        wifi = .waiting
        let since = Date()
        watch = Task { [weak self] in
            while -since.timeIntervalSinceNow < 120 {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard Self.onCameraWiFi() else {
                    let s = Int(-since.timeIntervalSinceNow)
                    LinkLog.shared.add("clips", "phone off the camera's Wi-Fi after \(s) s")
                    self?.wifi = .off(after: s)
                    return
                }
            }
            LinkLog.shared.add("clips", "phone still on the camera's Wi-Fi after 2 minutes")
            self?.wifi = .stillOn
        }
    }
    private var watch: Task<Void, Never>?

    private struct Problem: Error { var text: String }
    private static func words(_ e: Error) -> String {
        switch e {
        case let p as Problem: return p.text
        case CameraLinkError.noAnswer: return "The camera doesn't answer over Wi-Fi. Is the phone on the camera's Wi-Fi, with Local Network allowed for OpenHaldex in Settings?"
        case CameraLinkError.stale: return "The camera is still busy with an earlier connection. Try again in a minute."
        case CameraLinkError.noList: return "The camera didn't send its list of clips. Try again."
        default: return "The download failed: \(e.localizedDescription)"
        }
    }

    private func work(_ wants: [Want], taken: Set<String>, joinWithin: Double,
                      save: (String, String, URL, Bool) -> Void) async throws {
        phase = .bluetooth
        // Keeps the messages to the camera going for a while when the person is in Settings.
        // iOS ends the app if this isn't given back when the time is up.
        background = UIApplication.shared.beginBackgroundTask(withName: "Osmo clips") { [weak self] in self?.endBackground() }
        defer { endBackground() }
        // The remote has just let go of the camera; let it notice.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let keys = OsmoKeys()
        defer { keys.close() }
        let deadline = Date().addingTimeInterval(60)
        while keys.name == nil || keys.password == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
            phase = keys.asking ? .approve : .bluetooth
            if let p = keys.problem { throw Problem(text: p) }
            if Date() > deadline { throw Problem(text: "The camera didn't share its Wi-Fi. Is it on and close by?") }
        }

        if !Self.onCameraWiFi() {
            // Fails at once without the entitlement.
            if let name = keys.name, let password = keys.password, await Self.join(name, password) {
                for _ in 0..<20 where !Self.onCameraWiFi() { try await Task.sleep(nanoseconds: 500_000_000) }
            }
        }
        if !Self.onCameraWiFi() {
            phase = .join(name: keys.name ?? "", password: keys.password ?? "")
            let end = Date().addingTimeInterval(joinWithin)
            while !Self.onCameraWiFi() {
                try await Task.sleep(nanoseconds: 500_000_000)
                if Date() > end { throw Problem(text: "The phone didn't join the camera's Wi-Fi.") }
            }
        }

        phase = .listing
        await Self.poke()
        let pipe = UdpPipe()
        defer { pipe.close() }
        let files = CameraFiles(pipe: pipe)
        do {
            try await files.open()
            try await files.enterPlayback()
            // The store that had the last clip comes first. Asking for a card that isn't there takes 9 s.
            let first = UserDefaults.standard.string(forKey: "osmoStore") == "card" ? CameraClip.Store.card : .builtIn
            var clips: [CameraClip] = [], failure: Error?
            for store in [first, first == .card ? .builtIn : .card] {
                do { clips += try await files.clips(store) } catch is CancellationError { throw CancellationError() } catch { failure = error }
                // Every clip found by its own time or name, so the other store can't have a better one.
                var used = taken
                let all = wants.allSatisfy { w in
                    if let name = w.full { return clips.contains { $0.name == name } }
                    guard let c = CameraClip.match(clips, started: w.started, seconds: w.seconds, taken: used, newest: false) else { return false }
                    used.insert(c.name)
                    return true
                }
                if all { break }
            }
            if clips.isEmpty, let failure { throw failure }
            LinkLog.shared.add("clips", "\(clips.count) on the camera, newest " + clips.sorted { $0.name > $1.name }.prefix(3).map { "\($0.name) \($0.seconds) s" }.joined(separator: ", "))
            var used = taken, jobs: [(want: Want, clip: CameraClip, full: Bool)] = []
            for w in wants.reversed() {
                if let name = w.full {
                    if let c = clips.first(where: { $0.name == name }) { jobs.append((w, c, true)) }
                    continue
                }
                guard let c = CameraClip.match(clips, started: w.started, seconds: w.seconds, taken: used, newest: w.newest) else { continue }
                used.insert(c.name)
                jobs.append((w, c, false))
            }
            jobs += jobs.filter { $0.want.thenFull && !$0.full }.map { ($0.want, $0.clip, true) }
            guard !jobs.isEmpty else { throw Problem(text: "None of the \(clips.count) clips on the camera fits these runs. Is the camera's clock right?") }

            // The camera needs a sign of life every second, also during a download.
            let hold = Task.detached { await files.hold() }
            do {
                for full in [false, true] {
                    let some = jobs.filter { $0.full == full }
                    for (i, j) in some.enumerated() {
                        if full, !Self.room(for: j.clip) { throw Problem(text: "Not enough space on the phone for the full video. It stays on the camera.") }
                        phase = .downloading(i + 1, of: some.count, full: full)
                        UserDefaults.standard.set(j.clip.store == .card ? "card" : "builtIn", forKey: "osmoStore")
                        save(j.want.run, j.clip.name, try await self.download(j.clip, full: full), full)
                    }
                    UserDefaults.standard.set(true, forKey: "osmoClipsWorked")
                }
            } catch {
                hold.cancel()
                await hold.value
                throw error
            }
            hold.cancel()
            await hold.value
        } catch {
            await Self.release(files)
            throw error
        }
        await Self.release(files)
    }

    /// Leaves 2 GB free.
    private static func room(for c: CameraClip) -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { return true }
        return free > Int64(c.bytes) + 2_000_000_000
    }

    /// Back to filming, even when this task was cancelled for the next run.
    private static func release(_ files: CameraFiles) async {
        await Task.detached { await files.leave() }.value
    }

    private func download(_ c: CameraClip, full: Bool) async throws -> URL {
        let began = Date()
        guard let url = c.url(proxy: !full) else { throw Problem(text: "Unexpected clip name \(c.name).") }
        let setup = URLSessionConfiguration.ephemeral
        setup.allowsCellularAccess = false
        setup.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: setup)
        defer { session.finishTasksAndInvalidate() }
        var last: Error = Problem(text: "The camera didn't send the clip.")
        let meter = Meter { [weak self] p in Task { @MainActor in if self?.busy == true { self?.progress = p } } }
        defer { progress = nil }
        for attempt in 1...6 {
            try Task.checkCancellation()
            do {
                let (file, reply) = try await session.download(from: url, delegate: meter)
                let code = (reply as? HTTPURLResponse)?.statusCode ?? 0
                LinkLog.shared.add("clips", "\(url.absoluteString): \(code), \(reply.expectedContentLength) bytes")
                if code == 200 {
                    let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, s = max(0.1, -began.timeIntervalSinceNow)
                    let text = String(format: "%.0f MB in %.0f s (%.0f MB/s)", Double(bytes) / 1e6, s, Double(bytes) / 1e6 / s)
                    LinkLog.shared.add("clips", (full ? "full file " : "small copy ") + text)
                    if full { fullSpeed = text }
                    return file
                }
                try? FileManager.default.removeItem(at: file)
                last = Problem(text: "The camera answered \(code) for the clip.")
            } catch {
                if Task.isCancelled { throw CancellationError() }
                LinkLog.shared.add("clips", "\(url.absoluteString): \((error as NSError).domain) \((error as NSError).code)")
                last = error
            }
            // It also says "not found" when it is only busy (Osmosis).
            try await Task.sleep(nanoseconds: UInt64(attempt) * 700_000_000)
        }
        throw last
    }

    /// The camera opens its file link only after a pairing message on this port.
    private static func poke() async {
        let how = NWParameters.tcp
        how.requiredInterfaceType = .wifi
        let c = NWConnection(host: .init(Datalink.host), port: .init(integerLiteral: Datalink.pokePort), using: how)
        c.start(queue: .global())
        c.send(content: Data(Duml.encode(DJIPairing.pair(identity: OsmoKeys.identity))), completion: .contentProcessed { _ in })
        try? await Task.sleep(nanoseconds: 900_000_000)
        c.cancel()
    }

    private static func join(_ name: String, _ password: String) async -> Bool {
        let network = NEHotspotConfiguration(ssid: name, passphrase: password, isWEP: false)
        // Kept, so that iOS asks the person only once.
        network.joinOnce = false
        do { try await NEHotspotConfigurationManager.shared.apply(network) } catch {
            let e = error as NSError
            LinkLog.shared.add("clips", "join by the app: \(e.domain) \(e.code)")
            return e.domain == NEHotspotConfigurationErrorDomain && e.code == NEHotspotConfigurationError.alreadyAssociated.rawValue
        }
        LinkLog.shared.add("clips", "join by the app: accepted")
        return true
    }

    /// Whether the phone is online while it is on the camera's Wi-Fi: `phone` for every app, `app`
    /// for this one when it insists on mobile data. Asks the page iOS itself checks with.
    static func online() async -> (phone: Bool, app: Bool) {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: setup)
        defer { session.finishTasksAndInvalidate() }
        let page = try? await session.data(from: URL(string: "https://captive.apple.com/hotspot-detect.html")!).0
        let phone = page.map { String(decoding: $0, as: UTF8.self).contains("Success") } ?? false

        let how = NWParameters.tls
        how.requiredInterfaceType = .cellular
        let link = NWConnection(host: "captive.apple.com", port: 443, using: how)
        link.start(queue: .global())
        defer { link.cancel() }
        var app = false
        for _ in 0..<80 where !app {
            if case .ready = link.state { app = true } else { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        LinkLog.shared.add("test", "on the camera's Wi-Fi \(onCameraWiFi()), internet for every app \(phone), for this app over mobile data \(app)")
        return (phone, app)
    }

    /// The camera gives phones addresses in 192.168.2.x.
    static func onCameraWiFi() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var next = list
        while let i = next {
            next = i.pointee.ifa_next
            guard String(cString: i.pointee.ifa_name) == "en0", let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            if String(cString: host).hasPrefix("192.168.2.") { return true }
        }
        return false
    }
}

/// How far a download is.
private final class Meter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let tell: @Sendable (Double) -> Void
    private var watch: NSKeyValueObservation?
    private var last = 0.0
    init(_ tell: @escaping @Sendable (Double) -> Void) { self.tell = tell }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        last = 0
        watch = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let f = p.fractionCompleted
            guard let self, f - self.last >= 0.01 || f < self.last else { return }
            self.last = f
            self.tell(f)
        }
    }
}

private final class UdpPipe: DatagramPipe, @unchecked Sendable {
    private let link: NWConnection
    private let lock = NSLock()
    private var inbox: [[UInt8]] = []

    init() {
        let how = NWParameters.udp
        // The camera's Wi-Fi has no internet, so iOS would rather use mobile data.
        how.requiredInterfaceType = .wifi
        link = NWConnection(host: .init(Datalink.host), port: .init(integerLiteral: Datalink.port), using: how)
        link.start(queue: .global(qos: .userInitiated))
        listen()
    }
    func close() { link.cancel() }

    private func listen() {
        link.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data { self.lock.withLock { self.inbox.append([UInt8](data)) } }
            if error == nil { self.listen() }
        }
    }
    func send(_ b: [UInt8]) async { link.send(content: Data(b), completion: .contentProcessed { _ in }) }
    func receive(ms: Int) async -> [[UInt8]] {
        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
        return lock.withLock { defer { inbox = [] }; return inbox }
    }
}

/// Asks the camera over Bluetooth for its Wi-Fi name and password, and keeps the
/// Wi-Fi on until closed. The remote (OsmoLink) must have let go of the camera.
@MainActor
final class OsmoKeys: NSObject {
    private(set) var name: String?
    private(set) var password: String?
    private(set) var asking = false
    private(set) var problem: String?

    private var central: CBCentralManager?
    private var camera: CBPeripheral?
    private var arm: CBCharacteristic?
    private var writer: CBCharacteristic?
    private var paired = false, begun = false
    private var onlyWake = false
    /// The wake message is out, and the camera had a moment to act on it.
    private(set) var woken = false
    private var loop: Task<Void, Never>?

    /// The camera remembers this phone by it.
    nonisolated static var identity: String {
        let d = UserDefaults.standard
        if let s = d.string(forKey: "osmoFilesIdentity") { return s }
        let s = String(UUID().uuidString.lowercased().prefix(32))
        d.set(s, forKey: "osmoFilesIdentity")
        return s
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    /// Bluetooth messages that wake a sleeping Osmo Nano (Osmosis), and then let go of it.
    /// They also start its Wi-Fi, which nothing keeps awake here.
    static func wakeCamera() async {
        let keys = OsmoKeys()
        keys.onlyWake = true
        let end = Date().addingTimeInterval(8)
        while !keys.woken, keys.problem == nil, Date() < end, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
        LinkLog.shared.add("camera", keys.woken ? "wake message sent" : "wake message not sent")
        keys.close()
    }

    func close() {
        loop?.cancel()
        if let c = camera { central?.cancelPeripheralConnection(c) }
        camera = nil
    }

    private func send(_ f: Duml.Frame) {
        guard let c = camera, let w = writer else { return }
        c.writeValue(Data(Duml.encode(f)), for: w, type: .withoutResponse)
    }

    /// The order and pauses of DJI's own app; messages sent back to back get lost.
    private func begin() {
        guard !begun else { return }
        begun = true
        loop = Task { [weak self] in
            func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
            await pause(200)
            self?.send(DJIPairing.open)
            await pause(150)
            self?.send(DJIPairing.pair(identity: Self.identity))
            var second = 0
            while !Task.isCancelled {
                await pause(500)
                guard let self, !Task.isCancelled else { return }
                second += 1
                if !self.paired {
                    if !self.asking, second % 6 == 0 { self.send(DJIPairing.pair(identity: Self.identity)); await pause(150) }
                } else if !self.woken {
                    self.send(DJIPairing.wake)
                    await pause(500)
                    self.woken = true
                    if self.onlyWake { return }
                } else if self.name == nil {
                    self.send(DJIPairing.askName)
                    await pause(150)
                } else if self.password == nil {
                    self.send(DJIPairing.askPassword)
                    await pause(150)
                }
                if second % 2 == 0 { self.send(DJIPairing.keepAlive) }
            }
        }
    }

    private func received(_ f: Duml.Frame) {
        LinkLog.shared.message("camera", set: f.set, id: f.id, f.payload)
        if let a = DJIPairing.answer(f) { send(a) }
        switch DJIPairing.event(f) {
        case .paired: paired = true; asking = false
        case .askingOnScreen: asking = true
        case .name(let s): name = s
        case .password(let s): password = s
        case nil: break
        }
    }
}

extension OsmoKeys: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard central.state == .poweredOn else {
                if central.state == .poweredOff { self.problem = "Bluetooth is off." }
                if central.state == .unauthorized { self.problem = "Allow Bluetooth for OpenHaldex in Settings." }
                return
            }
            guard let s = UserDefaults.standard.string(forKey: OsmoLink.savedKey), let id = UUID(uuidString: s),
                  let p = central.retrievePeripherals(withIdentifiers: [id]).first else {
                self.problem = "Connect the camera first: start a session with the Osmo on and accept the phone on its screen."
                return
            }
            self.camera = p
            p.delegate = self
            central.connect(p)
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        LinkLog.shared.add("camera", "Bluetooth connected, \(p.maximumWriteValueLength(for: .withoutResponse)) bytes per message")
        p.discoverServices([OsmoLink.service])
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            // The Wi-Fi often stays up without Bluetooth, so this only matters before the password is here.
            LinkLog.shared.add("camera", "Bluetooth lost")
            guard self.camera != nil, self.password == nil else { return }
            self.loop?.cancel()
            self.begun = false
            self.paired = false
            central.connect(p)
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] where s.uuid == OsmoLink.service {
            p.discoverCharacteristics([OsmoLink.notifyChar, OsmoLink.writeChar], for: s)
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] {
                if c.uuid == OsmoLink.writeChar { self.writer = c }
                if c.uuid == OsmoLink.notifyChar { self.arm = c }
                // Both, or the camera takes every message and answers none.
                p.setNotifyValue(true, for: c)
            }
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let arm = self.arm, arm.isNotifying, self.writer?.isNotifying == true || c.uuid == OsmoLink.writeChar else { return }
            // DJI's app also writes 01 00 to the notify characteristic itself.
            if arm.properties.contains(.write) { p.writeValue(Data([1, 0]), for: arm, type: .withResponse) } else { self.begin() }
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated { self.begin() }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let d = c.value else { return }
            Duml.scan([UInt8](d)).forEach(self.received)
        }
    }
}
