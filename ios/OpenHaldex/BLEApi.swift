import CoreBluetooth
import Foundation

/// Talks to the OpenHaldex controller's JSON API over BLE. Every web UI
/// endpoint (`/api/status`, `/api/mode`, `/api/settings`, …) is reachable here
/// with the same request and response bodies. See
/// include/functions/net/ble_api.h in the firmware for the wire format.
@MainActor
final class BLEApi: NSObject, ObservableObject {
    enum LinkState: Equatable {
        case bluetoothOff, unauthorized, standby, scanning, connecting, ready
    }

    struct ApiError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    nonisolated static let advertisedService = CBUUID(string: "1FF8")
    nonisolated static let apiService = CBUUID(string: "4f480001-0000-4c44-8000-4f70656e4844")
    nonisolated static let rxChar = CBUUID(string: "4f480002-0000-4c44-8000-4f70656e4844")
    nonisolated static let txChar = CBUUID(string: "4f480003-0000-4c44-8000-4f70656e4844")
    nonisolated static let liveChar = CBUUID(string: "4f480004-0000-4c44-8000-4f70656e4844")

    @Published private(set) var state: LinkState = .bluetoothOff
    @Published private(set) var deviceName: String = ""
    /// The board closed the link itself: firmware v1.1.61+ keeps Bluetooth
    /// silent while driving (v1.1.63+: while the engine runs).
    @Published private(set) var silentWhileDriving = false
    /// Compact 5 Hz status (see LiveStatus): from the controller itself, or
    /// through TT-Engine while this link is down.
    @Published private(set) var live: LiveStatus?
    /// `live` comes through TT-Engine.
    @Published private(set) var relaying = false
    /// Asked TT-Engine to wake the controller's Bluetooth; waiting for it.
    @Published var waking = false
    /// Set by AppModel. While false there is no scan and no link: everything
    /// shown comes through TT-Engine, so the controller is left alone.
    private(set) var wanted = false
    private var direct: LiveStatus?
    private var relayed: LiveStatus?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var rxBuffer = Data()
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<(Int, Data), Error>] = [:]
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: Public API

    /// Performs one request. `body` is JSON-encoded (dictionary/array) or sent
    /// as-is when it is a String. Returns parsed JSON, or plain text wrapped in
    /// JSON for text endpoints (logs, dumps).
    @discardableResult
    func call(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil,
              timeout: TimeInterval = 20) async throws -> JSON {
        let (code, data) = try await raw(method, path, query: query, body: body, timeout: timeout)
        let json = JSON(data: data)
        guard (200..<300).contains(code) else {
            let msg = json["error"].string ?? String(data: data, encoding: .utf8) ?? ""
            throw ApiError(message: "HTTP \(code) \(msg)")
        }
        return json
    }

    func get(_ path: String, query: [String: String] = [:]) async throws -> JSON {
        try await call("GET", path, query: query)
    }

    func post(_ path: String, _ body: Any? = nil, timeout: TimeInterval = 20) async throws -> JSON {
        try await call("POST", path, body: body, timeout: timeout)
    }

    func text(_ path: String, query: [String: String] = [:]) async throws -> String {
        let (code, data) = try await raw("GET", path, query: query, body: nil, timeout: 30)
        let s = String(data: data, encoding: .utf8) ?? ""
        guard (200..<300).contains(code) else { throw ApiError(message: "HTTP \(code) \(s)") }
        return s
    }

    func setRelayed(_ s: LiveStatus?) {
        relayed = s
        updateLive()
    }

    private func updateLive() {
        let viaEngine = direct == nil && relayed != nil
        if relaying != viaEngine { relaying = viaEngine }
        let now = direct ?? relayed
        if live != now { live = now }
    }

    func setWanted(_ on: Bool) {
        guard wanted != on else { return }
        wanted = on
        if on {
            if peripheral == nil { startScan() }
        } else {
            if central.state == .poweredOn { central.stopScan() }
            silentWhileDriving = false
            failAll("Disconnected")
            reconnect()  // drops the link; startScan() then only goes to standby
        }
    }

    func reconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        rx = nil
        direct = nil
        updateLive()
        startScan()
    }

    // MARK: Request plumbing

    private func raw(_ method: String, _ path: String, query: [String: String], body: Any?,
                     timeout: TimeInterval) async throws -> (Int, Data) {
        // The firmware handles one request at a time; keep ours in order too.
        await acquire()
        defer { release() }

        guard state == .ready, let p = peripheral, let rx else {
            throw ApiError(message: silentWhileDriving ? "Connects with the engine off" : "Not connected")
        }

        var target = path
        if !query.isEmpty {
            var c = URLComponents()
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            target += "?" + (c.percentEncodedQuery ?? "")
        }
        var bodyData = Data()
        if let s = body as? String {
            bodyData = Data(s.utf8)
        } else if let body {
            bodyData = try JSONSerialization.data(withJSONObject: body)
        }

        let id = nextId
        nextId += 1
        var message = Data("\(id) \(method) \(target)\n".utf8)
        message.append(bodyData)

        let chunk = max(1, min(p.maximumWriteValueLength(for: .withResponse), 512) - 1)
        var packets: [Data] = []
        var offset = 0
        repeat {
            let end = min(offset + chunk, message.count)
            var flags: UInt8 = offset == 0 ? 0x01 : 0
            if end >= message.count { flags |= 0x02 }
            var packet = Data([flags])
            packet.append(message.subdata(in: offset..<end))
            packets.append(packet)
            offset = end
        } while offset < message.count

        // Register for the reply before sending so a fast response can't be missed.
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            for packet in packets {
                p.writeValue(packet, for: rx, type: .withResponse)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self.pending.removeValue(forKey: id)?.resume(throwing: ApiError(message: "Timed out"))
            }
        }
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    private func handleFragment(_ data: Data) {
        guard let flags = data.first else { return }
        if flags & 0x01 != 0 { rxBuffer = Data() }
        rxBuffer.append(data.dropFirst())
        guard flags & 0x02 != 0 else { return }

        let message = rxBuffer
        rxBuffer = Data()
        guard let nl = message.firstIndex(of: 0x0A) else { return }
        let header = String(decoding: message[message.startIndex..<nl], as: UTF8.self)
        let body = message.subdata(in: (nl + 1)..<message.endIndex)
        let parts = header.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let id = Int(parts[0]), let code = Int(parts[1]) else { return }
        pending.removeValue(forKey: id)?.resume(returning: (code, body))
    }

    private func failAll(_ reason: String) {
        let conts = pending
        pending.removeAll()
        conts.values.forEach { $0.resume(throwing: ApiError(message: reason)) }
    }

    private func startScan() {
        guard central.state == .poweredOn else { return }
        guard wanted else { state = .standby; return }
        state = .scanning
        // Firmware v1.1.25+ advertises the API service. Older firmware only
        // advertised 0x1FF8, which the powertrain logger board now also uses
        // for RaceChrono, so a 0x1FF8-only device is accepted only by name.
        central.scanForPeripherals(withServices: [Self.apiService, Self.advertisedService])
    }
}

extension BLEApi: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn: self.startScan()
            case .unauthorized: self.state = .unauthorized
            default: self.state = .bluetoothOff
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        let isOpenHaldex = uuids.contains(BLEApi.apiService) || name.hasPrefix("OpenHaldex")
        Task { @MainActor in
            guard self.wanted, self.peripheral == nil, isOpenHaldex else { return }
            central.stopScan()
            self.peripheral = peripheral
            self.deviceName = peripheral.name ?? "OpenHaldex"
            peripheral.delegate = self
            self.state = .connecting
            central.connect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([BLEApi.apiService])
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            self.peripheral = nil
            self.startScan()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        // A restart or lost range shows up as a timeout instead.
        let byBoard = (error as? CBError)?.code == .peripheralDisconnected
        Task { @MainActor in
            if let p = self.peripheral, p !== peripheral { return }  // a newer link
            self.peripheral = nil
            self.rx = nil
            self.direct = nil
            self.updateLive()
            self.silentWhileDriving = byBoard
            self.failAll("Disconnected")
            self.startScan()
        }
    }
}

extension BLEApi: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = peripheral.services?.first(where: { $0.uuid == BLEApi.apiService }) else {
            Task { @MainActor in self.state = .connecting }  // Old firmware without the API service.
            return
        }
        peripheral.discoverCharacteristics([BLEApi.rxChar, BLEApi.txChar, BLEApi.liveChar], for: s)
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        let chars = service.characteristics ?? []
        Task { @MainActor in
            for c in chars {
                if c.uuid == Self.rxChar { self.rx = c }
                if c.uuid == Self.txChar { peripheral.setNotifyValue(true, for: c) }
                if c.uuid == Self.liveChar {
                    // Reading an encrypted characteristic makes iOS pair
                    // ("Just Works") up front instead of on the first command.
                    peripheral.readValue(for: c)
                    peripheral.setNotifyValue(true, for: c)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor in
            if characteristic.uuid == Self.txChar, characteristic.isNotifying, self.rx != nil {
                self.state = .ready
                self.silentWhileDriving = false
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard let data = characteristic.value else { return }
        if characteristic.uuid == BLEApi.liveChar {
            let status = LiveStatus(data)
            Task { @MainActor in self.direct = status; self.updateLive() }
        } else if characteristic.uuid == BLEApi.txChar {
            Task { @MainActor in self.handleFragment(data) }
        }
    }
}

/// Decodes the controller's 15-byte live status (firmware ble_api.cpp sendLive).
struct LiveStatus: Equatable {
    /// Firmware `openhaldex_mode_t` order.
    static let modeNames = ["STOCK", "FWD", "5050", "6040", "7030", "8020", "9010", "SPEED", "THROTTLE", "MAP", "RPM", "MANUAL"]

    var mode = "STOCK"
    var effectiveMode = "STOCK"
    var lockTarget = 0
    var lockActual = 0
    var canReady = false
    var busFailure = false
    var tempProtection = false
    var couplingOpen = false
    var controllerDisabled = false
    var captureActive = false
    var clutchTempValid = false
    var learning = false
    var clutchTempC = 0
    var generation = 0
    var learnProgress = 0
    var chassisAgeMs = 0
    var haldexAgeMs = 0
    var chassisSeen = false
    var haldexSeen = false
    var reverse = false
    /// Steering wheel angle in degrees (nil on firmware without it).
    var steeringDeg: Double?
    /// Active preset id (nil = none / older firmware).
    var activePreset: Int?
    /// Board launch detector (firmware v1.1.23+): 0 idle, 1 armed, 2 running, 3 done, 4 aborted.
    var launchState = 0
    /// Running time, or the 0-100 km/h result when done, in ms.
    var launchMs = 0
    var throttle = 0
    var speedKmh = 0
    var rpm = 0
    var brakeBar = 0.0

    init?(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 15, b[0] == 1 else { return nil }
        func name(_ i: UInt8) -> String { Int(i) < Self.modeNames.count ? Self.modeNames[Int(i)] : "STOCK" }
        mode = name(b[1])
        effectiveMode = name(b[2])
        lockTarget = Int(b[3])
        lockActual = Int(b[4])
        canReady = b[5] & 0x01 != 0
        busFailure = b[5] & 0x02 != 0
        tempProtection = b[5] & 0x04 != 0
        couplingOpen = b[5] & 0x08 != 0
        controllerDisabled = b[5] & 0x10 != 0
        captureActive = b[5] & 0x20 != 0
        clutchTempValid = b[5] & 0x40 != 0
        learning = b[5] & 0x80 != 0
        clutchTempC = Int(Int16(bitPattern: UInt16(b[6]) | UInt16(b[7]) << 8))
        generation = Int(b[8])
        learnProgress = Int(b[9])
        chassisAgeMs = Int(UInt16(b[10]) | UInt16(b[11]) << 8)
        haldexAgeMs = Int(UInt16(b[12]) | UInt16(b[13]) << 8)
        chassisSeen = b[14] & 0x01 != 0
        haldexSeen = b[14] & 0x02 != 0
        reverse = b[14] & 0x04 != 0
        if b.count >= 17 {
            steeringDeg = Double(Int16(bitPattern: UInt16(b[15]) | UInt16(b[16]) << 8)) / 10
        }
        if b.count >= 18, b[17] != 255 {
            activePreset = Int(b[17])
        }
        if b.count >= 27 {
            launchState = Int(b[18])
            launchMs = Int(UInt16(b[19]) | UInt16(b[20]) << 8)
            throttle = Int(b[21])
            speedKmh = Int(b[22])
            rpm = Int(UInt16(b[23]) | UInt16(b[24]) << 8)
            brakeBar = Double(Int16(bitPattern: UInt16(b[25]) | UInt16(b[26]) << 8)) / 10
        }
    }
}
