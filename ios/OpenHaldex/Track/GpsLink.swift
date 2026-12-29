import CoreBluetooth
import Foundation

/// Bluetooth link to a Dragy (DRGLT), set up as Dragy's protocol document says.
/// Runs only while a track session or the Track page wants it.
@MainActor
final class GpsLink: NSObject, ObservableObject {
    enum LinkState: Equatable { case off, scanning, connecting, ready }

    nonisolated static let service = CBUUID(string: "FD00")
    nonisolated static let commandChar = CBUUID(string: "FD01")
    nonisolated static let dataChar = CBUUID(string: "FD02")
    nonisolated static let shakeChar = CBUUID(string: "FD03")
    nonisolated static let batteryChar = CBUUID(string: "FD04")

    @Published private(set) var state = LinkState.off {
        didSet { if state != oldValue { LinkLog.shared.add("dragy", "\(state) \(name)") } }
    }
    @Published private(set) var name = ""
    @Published private(set) var battery: Int?
    /// Fixes per second as they really arrive.
    @Published private(set) var rate = 0 {
        didSet { if abs(rate - oldValue) > 2 { LinkLog.shared.add("dragy", "\(rate) Hz") } }
    }
    /// The newest fix, refreshed once a second for the screen. `onFix` gets them all.
    @Published private(set) var shown: GPSFix?
    /// Set when the receiver can't run at 25 Hz as it is.
    @Published private(set) var problem: String?

    /// Every fix with the phone time it arrived (seconds since 1970).
    var onFix: ((GPSFix, Double) -> Void)?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var chars: [CBUUID: CBCharacteristic] = [:]
    private var stream = UBXStream()
    private var wanted = false
    private var setup: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var counted = 0
    private var last: GPSFix?
    private var performance: Bool?
    private var gotData = false
    private static let savedKey = "gpsPeripheral"

    func start() {
        guard !wanted else { return }
        wanted = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { search() }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.rate = self.counted
                self.counted = 0
                self.shown = self.last
                self.last = nil
            }
        }
    }

    func stop() {
        wanted = false
        ticker?.cancel()
        if central?.state == .poweredOn { central?.stopScan() }
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        clear()
        state = .off
    }

    private func clear() {
        setup?.cancel()
        peripheral = nil
        chars = [:]
        stream = UBXStream()
        last = nil
        shown = nil
        rate = 0
        counted = 0
        performance = nil
        gotData = false
    }

    private func search() {
        guard wanted, let central, central.state == .poweredOn, peripheral == nil else { return }
        // A known receiver reconnects by itself, also with the screen locked.
        if let s = UserDefaults.standard.string(forKey: Self.savedKey), let id = UUID(uuidString: s),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            adopt(p)
        }
        // Keep looking as well, in case it is a different Dragy today.
        if peripheral == nil { state = .scanning }
        central.scanForPeripherals(withServices: [Self.service])
    }

    private func adopt(_ p: CBPeripheral) {
        peripheral = p
        name = p.name ?? "Dragy"
        p.delegate = self
        state = .connecting
        central?.connect(p)
    }

    private func write(_ bytes: [UInt8]) {
        guard let p = peripheral, let c = chars[Self.commandChar] else { return }
        p.writeValue(Data(bytes), for: c, type: c.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    /// Sections 3.1 to 3.3 of Dragy's document, in its order.
    private func configure() {
        setup?.cancel()
        setup = Task { [weak self] in
            func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            self?.write(Dragy.askPerformance)
            await pause(2)
            guard let self, !Task.isCancelled else { return }
            if self.performance == true {
                self.write(Dragy.fourSystems)
                await pause(0.3)
                self.write(Dragy.rate25)
                await pause(0.3)
                self.write(Dragy.askRate)
                self.problem = nil
            } else {
                self.problem = "Dragy isn't in performance mode, so it stays at 10 Hz. Connect it once in the Dragy app, then come back."
            }
            await pause(3)
            guard !Task.isCancelled, !self.gotData else { return }
            // Not in Dragy's document: its own app answers a two-byte challenge first
            // (github.com/ezl0l/dragy-ble). Only tried when the documented way stays silent.
            if let p = self.peripheral, let c = self.chars[Self.shakeChar], c.properties.contains(.read) { p.readValue(for: c) }
        }
    }

    private func received(_ data: Data, at arrival: Double) {
        for frame in stream.push([UInt8](data)) {
            // Class 1 is position data, which stays out of the log.
            if frame.cls != 0x01 { LinkLog.shared.message("dragy", set: frame.cls, id: frame.id, frame.payload) }
            if let r = Dragy.reply(frame) {
                switch r {
                case .performance(let on): performance = on
                case .rate(let hz): if hz >= 20 { problem = nil }
                }
                continue
            }
            // Position packets come even without satellites; only their absence means trouble.
            if frame.cls == 0x01 { gotData = true }
            if let fix = GPSFix(frame) {
                counted += 1
                last = fix
                onFix?(fix, arrival)
            }
        }
    }

    private func lost() {
        LinkLog.shared.add("dragy", "connection lost")
        clear()
        guard wanted else { return }
        state = .scanning
        search()
    }
}

// The manager's queue is .main, so these run on the main actor, in order. The
// UBX stream is cut across notifications and must not be reordered by Tasks.
extension GpsLink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            if central.state == .poweredOn { self.search() } else { self.clear(); self.state = .off }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            guard self.wanted, self.state != .ready, p !== self.peripheral else { return }
            if let old = self.peripheral { central.cancelPeripheralConnection(old) }
            self.adopt(p)
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            guard p === self.peripheral else { return }
            central.stopScan()
            UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedKey)
        }
        p.discoverServices([GpsLink.service])
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if p === self.peripheral { self.lost() } }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if p === self.peripheral { self.lost() } }
    }
}

extension GpsLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] where s.uuid == GpsLink.service { p.discoverCharacteristics(nil, for: s) }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard p === self.peripheral else { return }
            for c in service.characteristics ?? [] { self.chars[c.uuid] = c }
            LinkLog.shared.add("dragy", "has " + (service.characteristics ?? []).map { "\($0.uuid.uuidString):\($0.properties.rawValue)" }.joined(separator: " "))
            if let c = self.chars[Self.batteryChar] { p.readValue(for: c) }
            if let c = self.chars[Self.dataChar] { p.setNotifyValue(true, for: c) }
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard p === self.peripheral, c.uuid == Self.dataChar, c.isNotifying, self.state != .ready else { return }
            self.state = .ready
            self.configure()
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        let arrival = Date().timeIntervalSince1970
        MainActor.assumeIsolated {
            guard p === self.peripheral, let d = c.value else { return }
            switch c.uuid {
            case Self.dataChar: self.received(d, at: arrival)
            case Self.batteryChar: if d.count >= 2 { self.battery = Int(d[d.startIndex + 1]) }
            case Self.shakeChar:
                guard d.count >= 2 else { return }
                let a = d[d.startIndex], b = d[d.startIndex + 1]
                p.writeValue(Data([a, b, a ^ b, a & b]), for: c, type: .withResponse)
                self.configure()
            default: break
            }
        }
    }
}
