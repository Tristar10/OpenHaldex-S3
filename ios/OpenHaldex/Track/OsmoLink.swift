import CoreBluetooth
import Foundation

/// Bluetooth remote for a DJI Osmo Action 4, 5 Pro or 6, using DJI's own remote
/// protocol (DJIRemote). Starts and stops recording and puts the camera to sleep; it
/// never touches settings or files. An iPhone can't send the special wake-up broadcast
/// DJI's remotes use, so `wake` tries other ways.
@MainActor
final class OsmoLink: NSObject, ObservableObject {
    enum LinkState: Equatable {
        case off, scanning, connecting
        /// The camera is asking on its screen whether this phone may connect.
        case approve
        case ready, rejected
    }

    nonisolated static let service = CBUUID(string: "FFF0")
    nonisolated static let notifyChar = CBUUID(string: "FFF4")
    nonisolated static let writeChar = CBUUID(string: "FFF5")

    @Published private(set) var state = LinkState.off {
        didSet { if state != oldValue { LinkLog.shared.add("remote", "\(state) \(name)") } }
    }
    @Published private(set) var name = ""
    @Published private(set) var recording = false {
        didSet { if recording != oldValue { LinkLog.shared.add("remote", recording ? "recording" : "not recording") } }
    }
    @Published private(set) var mode = ""
    @Published private(set) var status: DJIRemote.Status?
    @Published private(set) var problem: String?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writer: CBCharacteristic?
    private var wanted = false
    private var seq: UInt16 = 0
    private var loop: Task<Void, Never>?
    private var lastStatus = Date.distantPast
    /// The record command waiting for the camera's answer.
    private var pending: (seq: UInt16, on: Bool, sent: Date, tries: Int)?
    private var sleepAnswer: (seq: UInt16, ok: Bool?)?
    nonisolated static let savedKey = "osmoPeripheral"

    /// Who this remote is. The camera remembers it, so it must stay the same.
    private let identity: (id: UInt32, mac: [UInt8]) = {
        let d = UserDefaults.standard
        if let m = d.data(forKey: "osmoRemoteMac"), m.count == 6, let i = d.object(forKey: "osmoRemoteId") as? Int {
            return (UInt32(truncatingIfNeeded: i), [UInt8](m))
        }
        let id = UInt32.random(in: 1...UInt32.max), mac = (0..<6).map { _ in UInt8.random(in: 0...255) }
        d.set(Int(id), forKey: "osmoRemoteId")
        d.set(Data(mac), forKey: "osmoRemoteMac")
        return (id, mac)
    }()

    func start() {
        guard !wanted else { return }
        wanted = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { search() }
    }

    func stop() {
        wanted = false
        if central?.state == .poweredOn { central?.stopScan() }
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        clear()
        state = .off
    }

    /// Asks again after "rejected", or after the camera was off.
    func retry() { stop(); start() }

    func record(_ on: Bool) {
        guard state == .ready else { return }
        problem = nil
        if on, status?.cantFilm == true {
            // In photo mode it would take a photo. The command follows once it is in video mode (see
            // `received`), or with the first repeat.
            LinkLog.shared.add("remote", "-> video mode")
            pending = (nextSeq(), on, Date(), 0)
            send(DJIRemote.videoMode(seq: nextSeq()))
            return
        }
        pending = (nextSeq(), on, Date(), 1)
        LinkLog.shared.add("remote", on ? "-> record" : "-> stop")
        send(DJIRemote.record(on, seq: pending!.seq))
    }

    // MARK: Sleep

    /// Puts the camera to sleep and keeps the Bluetooth connection, which DJI says stays up:
    /// an Action 6 can't be reached again once it is gone. False when it didn't agree.
    func sleep() async -> Bool {
        guard state == .ready, !recording else { return false }
        let n = nextSeq()
        sleepAnswer = (n, nil)
        defer { sleepAnswer = nil }
        LinkLog.shared.add("remote", "-> sleep")
        send(DJIRemote.power(asleep: true, seq: n))
        // Nothing else may be sent once it sleeps (DJI), so the remote stops with it.
        loop?.cancel()
        guard await Self.wait(4, for: { sleepAnswer?.ok != nil || state != .ready }), sleepAnswer?.ok == true else {
            stop()
            return false
        }
        return true
    }

    /// What to send to a sleeping camera over the connection it kept.
    enum Waking: String { case power = "power command", button = "button press" }

    /// Tries to wake the camera and says how long it took. Nothing answered within a minute on a real
    /// Action 6, but it may have woken later, after the app had let go of it. So this lets go too and
    /// listens for up to 4 minutes. Leaves the remote running when the camera is awake.
    func wake(_ ways: [Waking]) async -> Int? {
        let began = Date()
        func awake(_ how: String) -> Int {
            let s = Int(-began.timeIntervalSinceNow.rounded())
            LinkLog.shared.add("remote", "awake after \(s) s, \(how)")
            return s
        }
        for way in ways {
            guard state == .ready else { LinkLog.shared.add("remote", "no \(way.rawValue): not connected"); continue }
            LinkLog.shared.add("remote", "-> \(way.rawValue)")
            let since = Date()
            send(way == .power ? DJIRemote.power(asleep: false, seq: nextSeq()) : DJIRemote.pressQS(seq: nextSeq()))
            // A sleeping camera sends nothing, so any status means that it is awake.
            keepAsking()
            if await Self.wait(12, for: { state == .ready && lastStatus > since && status?.asleep != true }) { return awake("still connected") }
        }
        stop()
        let end = Date().addingTimeInterval(240)
        while Date() < end, !Task.isCancelled {
            LinkLog.shared.add("remote", "listening for the camera")
            let since = Date()
            listening = true
            central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            let heard = await Self.wait(end.timeIntervalSinceNow, for: { heardAt > since })
            listening = false
            central?.stopScan()
            guard heard else { break }
            start()
            if await Self.wait(15, for: { state == .ready && lastStatus > since && status?.asleep != true }) { return awake("after letting go") }
            stop()
        }
        LinkLog.shared.add("remote", "didn't wake")
        return nil
    }
    private var listening = false
    private var heardAt = Date.distantPast

    private static func wait(_ seconds: Double, for done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return false }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return false }
        }
        return true
    }

    private func clear() {
        loop?.cancel()
        peripheral = nil
        writer = nil
        pending = nil
        recording = false
        status = nil
        mode = ""
    }

    private func nextSeq() -> UInt16 { seq &+= 1; return seq }

    private func send(_ f: DJIRemote.Frame) {
        guard let p = peripheral, let w = writer else { return }
        p.writeValue(Data(DJIRemote.encode(f)), for: w, type: .withoutResponse)
    }

    private func search() {
        guard wanted, let central, central.state == .poweredOn, peripheral == nil else { return }
        if let s = UserDefaults.standard.string(forKey: Self.savedKey), let id = UUID(uuidString: s),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            adopt(p)
            return
        }
        state = .scanning
        // Cameras are recognised by DJI's company id, which iOS can't filter on.
        central.scanForPeripherals(withServices: nil)
    }

    private func adopt(_ p: CBPeripheral) {
        central?.stopScan()
        peripheral = p
        name = p.name ?? "Osmo"
        p.delegate = self
        state = .connecting
        central?.connect(p)
    }

    private func ask() {
        problem = nil
        state = .approve
        send(DJIRemote.connect(deviceId: identity.id, mac: identity.mac, code: .random(in: 0...9999), seq: nextSeq()))
        keepAsking()
    }

    private func keepAsking() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard state == .ready else { return }
        // An Action 6 is reported to answer the subscription once and then go quiet
        // (Osmosis, RsdkController), so ask again whenever nothing came for 2 s.
        if -lastStatus.timeIntervalSinceNow > 2 { send(DJIRemote.subscribe(seq: nextSeq())) }
        guard var p = pending, -p.sent.timeIntervalSinceNow > 1.5 else { return }
        if p.tries < 3 {
            p.tries += 1
            p.sent = Date()
            pending = p
            // Same number again: a repeat, not a second press.
            send(DJIRemote.record(p.on, seq: p.seq))
        } else {
            pending = nil
            problem = p.on ? "The camera didn't confirm recording. Check its screen." : "The camera didn't confirm the stop. Check its screen."
        }
    }

    private func received(_ f: DJIRemote.Frame) {
        LinkLog.shared.message("remote", set: f.set, id: f.id, f.payload)
        if let v = DJIRemote.verdict(f) {
            guard v == .approved else { state = .rejected; problem = "The camera refused. Tap Retry and accept on its screen."; return }
            send(DJIRemote.acceptVerdict(deviceId: identity.id, seq: f.seq))
            state = .ready
            if let p = peripheral { UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedKey) }
            send(DJIRemote.subscribe(seq: nextSeq()))
        } else if f.set == 0x00, f.id == 0x1A, f.isResponse, let a = sleepAnswer, f.seq == a.seq {
            sleepAnswer = (a.seq, f.payload.first == 0)
        } else if f.set == 0x1D, f.id == 0x03, f.isResponse, let p = pending, f.seq == p.seq {
            pending = nil
            if f.payload.first == 0 {
                recording = p.on
                problem = nil
            } else {
                problem = p.on ? "The camera refused to record. Is it in video mode, with space on the card?" : "The camera refused to stop."
            }
        } else if let s = DJIRemote.status(f) {
            lastStatus = Date()
            status = s
            recording = s.recording
            if !s.cantFilm, let p = pending, p.on, p.tries == 0 {
                pending = (p.seq, true, Date(), 1)
                LinkLog.shared.add("remote", "-> record")
                send(DJIRemote.record(true, seq: p.seq))
            }
            if s.tooHot { problem = "The camera is too hot to record." }
        } else if let m = DJIRemote.modeText(f) {
            lastStatus = Date()
            mode = m
        }
    }

    private func lost() {
        LinkLog.shared.add("remote", "connection lost")
        clear()
        if wanted { state = .scanning; search() } else { state = .off }
    }
}

extension OsmoLink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            if central.state == .poweredOn { self.search() } else { self.clear(); self.state = .off }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let maker = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data ?? Data()
        MainActor.assumeIsolated {
            if self.listening {
                guard p.identifier.uuidString == UserDefaults.standard.string(forKey: Self.savedKey) else { return }
                self.heardAt = Date()
                LinkLog.shared.message("heard", set: 0, id: 0, [UInt8](maker))
                return
            }
            guard DJIRemote.isCamera(manufacturer: [UInt8](maker)) || (p.name ?? "").hasPrefix("OsmoAction") else { return }
            guard self.wanted, self.peripheral == nil else { return }
            self.adopt(p)
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([OsmoLink.service])
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if p === self.peripheral { self.lost() } }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if p === self.peripheral { self.lost() } }
    }
}

extension OsmoLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] where s.uuid == OsmoLink.service {
            p.discoverCharacteristics([OsmoLink.notifyChar, OsmoLink.writeChar], for: s)
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard p === self.peripheral else { return }
            for c in service.characteristics ?? [] {
                if c.uuid == Self.writeChar { self.writer = c }
                if c.uuid == Self.notifyChar { p.setNotifyValue(true, for: c) }
            }
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard p === self.peripheral, c.uuid == Self.notifyChar, c.isNotifying, self.state == .connecting else { return }
            self.ask()
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard p === self.peripheral, let d = c.value, let f = DJIRemote.decode([UInt8](d)) else { return }
            self.received(f)
        }
    }
}
