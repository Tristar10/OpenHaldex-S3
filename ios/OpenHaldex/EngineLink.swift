import CoreBluetooth
import Foundation

/// Read-only link to the powertrain logger board ("TT-Engine",
/// mqbtelemetryreader v0.1.0+). It is a second, independent peripheral: the
/// OpenHaldex controller stays on BLEApi. Uses its own central manager so the
/// two scans never interfere, and only ever matches the engine service, so
/// TT-Engine can never be mistaken for the OpenHaldex board.
@MainActor
final class EngineLink: NSObject, ObservableObject {
    enum LinkState: Equatable { case off, scanning, connecting, ready }

    nonisolated static let service = CBUUID(string: "4f480101-0000-4c44-8000-4f70656e4844")
    nonisolated static let liveChar = CBUUID(string: "4f480104-0000-4c44-8000-4f70656e4844")

    @Published private(set) var state: LinkState = .off
    @Published private(set) var status: EngineStatus?
    @Published private(set) var deviceName = ""

    /// Fresh powertrain data, if any (nil when disconnected or stale).
    var fresh: EngineStatus? {
        if let demo = Self.demo { return demo }
        guard state == .ready, let status, status.powertrainFresh else { return nil }
        return status
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?

    override init() {
        super.init()
        if Self.demo != nil { state = .ready; status = Self.demo; deviceName = "TT-Engine"; return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func reconnect() {
        guard central != nil else { return }
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        status = nil
        start()
    }

    private func start() {
        guard central.state == .poweredOn, peripheral == nil else { return }
        // RaceChrono may already hold a link to TT-Engine; iOS shares it.
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.service]).first {
            adopt(p)
            return
        }
        state = .scanning
        central.scanForPeripherals(withServices: [Self.service])
    }

    private func adopt(_ p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        deviceName = p.name ?? "TT-Engine"
        p.delegate = self
        state = .connecting
        central.connect(p)
    }

    private func lost() {
        peripheral = nil
        status = nil
        state = .off
        start()
    }

    /// Screenshot / simulator aid: launch with `-demoEngine 1`.
    static let demo: EngineStatus? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-demoEngine"), i + 1 < a.count, a[i + 1] == "1" else { return nil }
        return EngineStatus.sample
    }()
}

extension EngineLink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            if central.state == .poweredOn { self.start() } else { self.state = .off; self.peripheral = nil }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        Task { @MainActor in
            guard self.peripheral == nil else { return }
            self.adopt(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([EngineLink.service])
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in self.lost() }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in self.lost() }
    }
}

extension EngineLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = peripheral.services?.first(where: { $0.uuid == EngineLink.service }) else { return }
        peripheral.discoverCharacteristics([EngineLink.liveChar], for: s)
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == EngineLink.liveChar }) else { return }
        peripheral.readValue(for: c)
        peripheral.setNotifyValue(true, for: c)
        Task { @MainActor in self.state = .ready }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard characteristic.uuid == EngineLink.liveChar, let d = characteristic.value else { return }
        let s = EngineStatus(d)
        Task { @MainActor in if let s { self.status = s } }
    }
}

/// TT-Engine live packet v1, 24 bytes little-endian, 10 Hz.
/// Missing values are u8 0xFF / u16 0xFFFF / s16 0x7FFF and decode to nil.
struct EngineStatus: Equatable {
    var powertrainFresh = false
    var espNowLink = false
    var cockpitLink = false
    var ignitionOn = false
    var ignitionKnown = false
    var rpm: Int?
    var torqueNm: Int?
    var torqueReqNm: Int?
    /// Boost gauge pressure, mbar (negative = vacuum).
    var boostMbar: Int?
    var mapRelMbar: Int?
    var pedalPct: Double?
    var gearRaw: Int?
    var coolantC: Int?
    var oilC: Int?
    var intakeC: Int?
    var oilPressureBar: Double?
    var framesPerSec: Int?
    var rpmAgeMs: Int?
    var uptimeS: Int?

    init() {}

    init?(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 24, b[0] == 1 else { return nil }
        func u8(_ i: Int) -> Int? { b[i] == 0xFF ? nil : Int(b[i]) }
        func u16(_ i: Int) -> Int? {
            let v = UInt16(b[i]) | UInt16(b[i + 1]) << 8
            return v == 0xFFFF ? nil : Int(v)
        }
        func s16(_ i: Int) -> Int? {
            let v = Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8)
            return v == 0x7FFF ? nil : Int(v)
        }
        let f = b[1]
        powertrainFresh = f & 0x01 != 0
        espNowLink = f & 0x02 != 0
        cockpitLink = f & 0x04 != 0
        ignitionOn = f & 0x08 != 0
        ignitionKnown = f & 0x10 != 0
        rpm = u16(2)
        torqueNm = s16(4)
        torqueReqNm = s16(6)
        boostMbar = s16(8)
        mapRelMbar = u16(10)
        pedalPct = u8(12).map { Double($0) / 2 }
        gearRaw = u8(13)
        coolantC = u8(14).map { $0 - 40 }
        oilC = u8(15).map { $0 - 40 }
        intakeC = u8(16).map { $0 - 40 }
        oilPressureBar = u8(17).map { Double($0) / 10 }
        framesPerSec = u16(18)
        rpmAgeMs = u16(20)
        uptimeS = u16(22)
    }

    static var sample: EngineStatus {
        var s = EngineStatus()
        s.powertrainFresh = true; s.espNowLink = true; s.cockpitLink = true
        s.ignitionOn = true; s.ignitionKnown = true
        s.rpm = 3450; s.torqueNm = 312; s.torqueReqNm = 330
        s.boostMbar = 1240; s.mapRelMbar = 2240; s.pedalPct = 72.5; s.gearRaw = 3
        s.coolantC = 91; s.oilC = 104; s.intakeC = 34; s.oilPressureBar = 3.8
        s.framesPerSec = 412; s.rpmAgeMs = 12; s.uptimeS = 1834
        return s
    }
}
