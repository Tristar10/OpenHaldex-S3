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
    /// JSON API (v0.1.3+), same framing as the OpenHaldex board's ble_api.
    nonisolated static let rxChar = CBUUID(string: "4f480102-0000-4c44-8000-4f70656e4844")
    nonisolated static let txChar = CBUUID(string: "4f480103-0000-4c44-8000-4f70656e4844")

    @Published private(set) var state: LinkState = .off
    @Published private(set) var status: EngineStatus?
    @Published private(set) var deviceName = ""
    /// The board's JSON API is reachable (firmware v0.1.3+).
    @Published private(set) var apiReady = false
    /// OpenHaldex's live status as TT-Engine hears it over ESP-NOW (v0.1.32+),
    /// nil once it is older than 2 s. See docs/HALDEX_RELAY.md.
    @Published private(set) var relayed: LiveStatus?

    /// The board's RaceChrono feed: every car value at about 16/s instead of the
    /// live packet's 10 and 5. Only subscribed during a track session.
    nonisolated static let fastService = CBUUID(string: "1FF8")
    nonisolated static let fastDataChar = CBUUID(string: "0001")
    nonisolated static let fastFilterChar = CBUUID(string: "0002")
    /// Each packet with the phone time it arrived (seconds since 1970).
    var onCarPacket: ((CarPacket, Double) -> Void)?
    private var fastData: CBCharacteristic?
    private var fastFilter: CBCharacteristic?
    private var wantsFastData = false

    func setFastData(_ on: Bool) {
        wantsFastData = on
        guard let p = peripheral, let c = fastData else { return }
        p.setNotifyValue(on, for: c)
        if on { requestFastData(CarPacket.pids) }
    }

    func requestFastData(_ pids: [UInt32]) {
        guard wantsFastData, let p = peripheral, let c = fastFilter else { return }
        for pid in pids { p.writeValue(Data(CarPacket.allow(pid, everyMs: 50)), for: c, type: .withResponse) }
    }

    /// Fresh powertrain data, if any (nil when disconnected or stale).
    var fresh: EngineStatus? {
        if let demo = Self.demo { return demo }
        guard state == .ready, let status, status.powertrainFresh else { return nil }
        return status
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private let pipe = BLEJsonPipe()
    private var attempt = 0
    private static let connectPatience: UInt64 = 10

    // MARK: JSON API

    func call(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil,
              timeout: TimeInterval = 20) async throws -> JSON {
        if Self.demo != nil { return Self.demoResponse(path) }
        guard apiReady, let p = peripheral, let rx else {
            throw BLEApi.ApiError(message: state == .ready ? "TT-Engine firmware has no API (v0.1.3+ needed)" : "TT-Engine not connected")
        }
        let (code, data) = try await pipe.request(p, write: rx, method: method, path: path, query: query,
                                                  body: body, timeout: timeout)
        let json = JSON(data: data)
        guard (200..<300).contains(code) else {
            throw BLEApi.ApiError(message: "HTTP \(code) \(json["error"].string ?? String(decoding: data, as: UTF8.self))")
        }
        return json
    }

    func get(_ path: String) async throws -> JSON { try await call("GET", path) }

    override init() {
        super.init()
        if Self.demo != nil { state = .ready; status = Self.demo; deviceName = "TT-Engine"; return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func reconnect() {
        guard central != nil else { return }
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        rx = nil
        fastData = nil
        fastFilter = nil
        apiReady = false
        pipe.failAll("Disconnected")
        status = nil
        relayed = nil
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
        watchConnecting(p)
    }

    /// iOS never gives up on a connection, and nothing else notices a setup that
    /// stops halfway. Not fully up in time: drop it and search again.
    private func watchConnecting(_ p: CBPeripheral) {
        attempt += 1
        let mine = attempt
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.connectPatience * 1_000_000_000)
            guard let self, self.attempt == mine, self.peripheral === p else { return }
            // Firmware before v0.1.3 has no API (rx stays nil) and is fine without.
            let up = self.state == .ready && self.status != nil && (self.rx == nil || self.apiReady)
            if !up { self.reconnect() }
        }
    }

    private func lost() {
        peripheral = nil
        rx = nil
        fastData = nil
        fastFilter = nil
        apiReady = false
        pipe.failAll("Disconnected")
        status = nil
        relayed = nil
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
            if central.state == .poweredOn { self.start() } else {
                self.state = .off; self.peripheral = nil; self.apiReady = false; self.status = nil; self.relayed = nil
            }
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
        peripheral.discoverServices([EngineLink.service, EngineLink.fastService])
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            if let p = self.peripheral, p !== peripheral { return }  // a newer link
            self.lost()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            if let p = self.peripheral, p !== peripheral { return }  // a newer link
            self.lost()
        }
    }
}

extension EngineLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = peripheral.services?.first(where: { $0.uuid == EngineLink.service }) else { return }
        peripheral.discoverCharacteristics([EngineLink.liveChar, EngineLink.rxChar, EngineLink.txChar], for: s)
        if let f = peripheral.services?.first(where: { $0.uuid == EngineLink.fastService }) {
            peripheral.discoverCharacteristics([EngineLink.fastDataChar, EngineLink.fastFilterChar], for: f)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        let chars = service.characteristics ?? []
        if service.uuid == EngineLink.fastService {
            Task { @MainActor in
                self.fastData = chars.first { $0.uuid == Self.fastDataChar }
                self.fastFilter = chars.first { $0.uuid == Self.fastFilterChar }
                if self.wantsFastData { self.setFastData(true) }
            }
            return
        }
        Task { @MainActor in
            for c in chars {
                if c.uuid == Self.liveChar { peripheral.readValue(for: c); peripheral.setNotifyValue(true, for: c) }
                if c.uuid == Self.rxChar { self.rx = c }
                if c.uuid == Self.txChar { peripheral.setNotifyValue(true, for: c) }
            }
            self.state = .ready
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor in
            if characteristic.uuid == Self.txChar, characteristic.isNotifying, self.rx != nil { self.apiReady = true }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard let d = characteristic.value else { return }
        if characteristic.uuid == EngineLink.txChar {
            Task { @MainActor in self.pipe.handleFragment(d) }
            return
        }
        if characteristic.uuid == EngineLink.fastDataChar {
            let arrival = Date().timeIntervalSince1970
            guard let packet = CarPacket(notification: [UInt8](d)) else { return }
            Task { @MainActor in self.onCarPacket?(packet, arrival) }
            return
        }
        guard characteristic.uuid == EngineLink.liveChar else { return }
        let s = EngineStatus(d)
        let relay = LiveStatus(relayedIn: d)
        Task { @MainActor in
            if let s { self.status = s }
            if relay != self.relayed { self.relayed = relay }
        }
    }
}

extension EngineLink {
    /// Canned API replies for `-demoEngine 1`.
    static func demoResponse(_ path: String) -> JSON {
        switch path {
        case "/api/status":
            return JSON(["version": "v0.1.3", "heap": 142000,
                         "can": ["ready": true, "framesPerSec": 412],
                         "openhaldex": ["linked": true, "channel": 6, "packets": 18234, "lost": 12, "maxGapMs": 80],
                         "power": ["ignitionSource": "ZAS_Kl_15", "heldBy": "ignition", "sleepCount": 3, "wakeCause": "can"],
                         "mmi": ["ssid": "MMI-Hotspot", "staConnected": true, "linked": true, "rttMs": 9,
                                 "huRx": 9120, "huLost": 2, "channelsInLast": 9]])
        case "/api/live":
            return JSON(["values": ["rpm": 3450, "boost_mbar": 1240, "torque_nm": 312, "coolant_c": 91, "gear": 3],
                         "ageMs": ["rpm": 12, "boost_mbar": 20, "torque_nm": 12, "coolant_c": 480, "gear": 15],
                         "min": ["rpm": 760, "boost_mbar": -620, "torque_nm": -45, "coolant_c": 22, "gear": 0],
                         "max": ["rpm": 6680, "boost_mbar": 1610, "torque_nm": 398, "coolant_c": 96, "gear": 6]])
        case "/api/events":
            return JSON(["total": 41, "uptimeMs": 600_000, "events": [
                ["ms": 540_000, "key": "kl15", "to": 1],
                ["ms": 560_000, "key": "ge_selector", "from": 5, "to": 8],
                ["ms": 590_000, "key": "gear", "from": 1, "to": 2],
                ["ms": 598_000, "key": "gear", "from": 2, "to": 3],
            ]])
        case "/api/uds":
            return JSON(["compiled": true, "enabled": true, "mcp2515": true, "polling": true, "requests": 5120,
                         "answers": 5098, "timeouts": 22, "negative": 0, "lastNrc": 0, "txFail": 0, "rttMs": 14,
                         "lastAnswerAgeMs": 80])
        case "/api/wifi":
            return JSON(["ssid": "MMI-Hotspot", "staConnected": true, "linked": true])
        case "/api/sniff":
            return JSON(["seconds": 15, "ids": [
                ["id": 0x107, "hz": 50.0, "data": "00 03 F8 00 80 3A 00 00"],
                ["id": 0x0FD, "hz": 100.0, "data": "12 34 56 78 9A BC DE F0"],
                ["id": 0x3C0, "hz": 10.0, "data": "00 00 03 00"],
            ]])
        default:
            return JSON(["ok": true])
        }
    }
}

extension LiveStatus {
    /// Bytes 31-63 of TT-Engine's live packet: age in 20 ms steps (255 = none),
    /// then OpenHaldex's 27-byte live status and its Bluetooth state.
    init?(relayedIn d: Data) {
        let b = [UInt8](d)
        guard b.count >= 64, b[31] < 100 else { return nil }
        self.init(Data(b[32..<59]))
    }
}

/// TT-Engine live packet v1, 24 bytes little-endian (64 since v0.1.32), 10 Hz.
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
    /// GE_Zielgang: 0 P/N, 1-7, 8 R (TT-Engine v0.1.5+; MO_Istgang before).
    var gearRaw: Int?
    /// GE_Fahrstufe: 5 P, 6 R, 7 N, 8 D, 9 S (byte 24, v0.1.5+).
    var selector: Int?
    /// Ignition timing, degrees (ECU DID 0x2004 over OBD; v0.1.6+, bytes 25-26).
    var timingDeg: Double?
    /// Knock retard cylinders 1-4, degrees (DIDs 0x200A-D; bytes 27-30).
    var knockDeg: [Double?] = [nil, nil, nil, nil]
    /// Most negative (worst) knock retard of the four.
    var worstKnockDeg: Double? { knockDeg.compactMap { $0 }.min() }

    /// "D3", "S2", "R", "P", "N"; nil when nothing is known.
    var gearText: String? {
        let letter: String? = switch selector {
        case 5: "P"
        case 6: "R"
        case 7: "N"
        case 8: "D"
        case 9: "S"
        case 14: "M"  // Tiptronic gate (DQ381 DID 0x3808 via TT-Engine OBD)
        default: nil
        }
        if letter == "R" || gearRaw == 8 { return "R" }
        if let letter {
            if letter == "P" || letter == "N" { return letter }
            if let g = gearRaw, (1...7).contains(g) { return letter + String(g) }
            return letter
        }
        guard let g = gearRaw else { return nil }
        return g == 0 ? "P/N" : String(g)
    }
    var coolantC: Int?
    var oilC: Int?
    var intakeC: Int?
    var oilPressureBar: Double?
    /// Estimated crank power from the ECU's actual torque: hp = Nm × rpm / 7121.
    var estHp: Int? {
        guard let t = torqueNm, let r = rpm, t > 0 else { return rpm == nil || torqueNm == nil ? nil : 0 }
        return Int((Double(t) * Double(r) / 7121).rounded())
    }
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
        if b.count >= 25 { selector = u8(24) }
        if b.count >= 31 {
            timingDeg = s16(25).map { Double($0) / 100 }
            knockDeg = (27...30).map { b[$0] == 0x7F ? nil : Double(Int8(bitPattern: b[$0])) / 10 }
        }
    }

    static var sample: EngineStatus {
        var s = EngineStatus()
        s.powertrainFresh = true; s.espNowLink = true; s.cockpitLink = true
        s.ignitionOn = true; s.ignitionKnown = true
        s.rpm = 3450; s.torqueNm = 312; s.torqueReqNm = 330
        s.boostMbar = 1240; s.mapRelMbar = 2240; s.pedalPct = 72.5; s.gearRaw = 3; s.selector = 8
        s.timingDeg = 14.25; s.knockDeg = [0, -1.5, 0, -0.8]
        s.coolantC = 91; s.oilC = 104; s.intakeC = 34; s.oilPressureBar = 3.8
        s.framesPerSec = 412; s.rpmAgeMs = 12; s.uptimeS = 1834
        return s
    }
}
