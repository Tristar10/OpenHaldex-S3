import Combine
import Foundation
import SwiftUI

/// Shared state: the link plus the latest `/api/status`. The home screen runs
/// off the 5 Hz BLE live channel, so the full multi-kilobyte status JSON is only
/// polled every 5 s (and refreshed right after every change / pull-to-refresh).
@MainActor
final class AppModel: ObservableObject {
    /// One instance for the UI and the Siri/Shortcuts intents (same BLE link).
    static let shared = AppModel()
    let api = BLEApi()
    /// Optional TT-Engine powertrain board (second BLE peripheral).
    let engine = EngineLink()
    /// CSV drive logger over both boards' live data.
    let logger = DriveLogger()
    /// Session peaks and threshold alerts.
    let monitor = SessionMonitor()
    /// Runs, GPS, camera and coaching at an event.
    let track = TrackSession()
    @Published private(set) var status = JSON(nil)
    @Published private(set) var lastError: String?
    @Published var toast: String?
    private var pollTask: Task<Void, Never>?
    private var subs = Set<AnyCancellable>()

    // The controller's Bluetooth is silent while driving. TT-Engine can wake it
    // for a short lease (docs/HALDEX_RELAY.md); it is renewed while a Haldex
    // page is open or a request is running, and released shortly after.
    private var holdingPage = false
    private var requestsRunning = 0
    private var lastLease = Date.distantPast
    private var releaseTask: Task<Void, Never>?
    /// A request just finished: keep the link a little for the next one.
    private var releasing = false
    /// No Haldex values through TT-Engine since then (nil: they are coming).
    private var relayMissingSince: Date? = Date()
    private var lastTick = Date()
    private static let leaseSeconds = 20

    init() {
        logger.attach(api: api, engine: engine)
        track.attach(engine: engine)
        monitor.attach(api: api, engine: engine) { [weak self] msg in self?.toast = msg }
        engine.$relayed.sink { [weak self] in self?.api.setRelayed($0) }.store(in: &subs)
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.updateDirect()
                await self?.keepLease()
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshStatus()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    /// The controller itself is connected (needed to change anything).
    var connected: Bool { api.state == .ready || Mock.enabled }
    /// Live Haldex values are coming in, directly or through TT-Engine.
    var haldexLive: Bool { connected || api.live != nil }
    /// TT-Engine hears the controller and can wake its Bluetooth.
    var canWake: Bool { engine.apiReady && engine.relayed != nil }

    /// The app connects to the controller only to change or read something
    /// there, never just for live values. Without TT-Engine's relay for a
    /// while (board absent, or the link switched off) it connects as before.
    private func updateDirect() {
        let now = Date()
        // Just back from the background: give TT-Engine time to reconnect.
        if now.timeIntervalSince(lastTick) > 3 { relayMissingSince = now }
        lastTick = now
        if engine.relayed != nil { relayMissingSince = nil }
        else if relayMissingSince == nil { relayMissingSince = now }
        let patience: Double = engine.apiReady ? 20 : 10
        let noRelay = relayMissingSince.map { now.timeIntervalSince($0) > patience } ?? false
        api.setWanted(holdingPage || requestsRunning > 0 || releasing || noRelay)
    }

    /// A page that works on the controller is open and the phone is in use.
    func holdHaldex(_ on: Bool) {
        guard holdingPage != on else { return }
        holdingPage = on
        if on {
            releaseTask?.cancel()
            releasing = false
            lastLease = .distantPast
            updateDirect()
            Task { await keepLease() }
        } else {
            releaseSoon(after: 0)
        }
    }

    private func keepLease() async {
        guard holdingPage || requestsRunning > 0, canWake, -lastLease.timeIntervalSinceNow > 5 else { return }
        try? await lease(Self.leaseSeconds)
    }

    private func lease(_ seconds: Int) async throws {
        lastLease = Date()
        do {
            _ = try await engine.call("POST", "/api/haldex/bluetooth", body: ["seconds": seconds], timeout: 5)
        } catch {
            lastLease = .distantPast
            throw error
        }
    }

    private func releaseSoon(after seconds: Double) {
        releaseTask?.cancel()
        releasing = true
        releaseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.holdingPage, self.requestsRunning == 0 else { return }
            self.releasing = false
            self.updateDirect()
            guard self.canWake else { return }
            try? await self.lease(0)
        }
    }

    /// Runs one request on the controller, waking its Bluetooth first if needed.
    func withController<T>(_ work: () async throws -> T) async throws -> T {
        releaseTask?.cancel()
        requestsRunning += 1
        updateDirect()
        defer {
            requestsRunning -= 1
            if requestsRunning == 0 { releaseSoon(after: 8) }
        }
        if connected {
            Task { await keepLease() }
        } else if canWake {
            try await wake()
        } else {
            try await waitConnected(6)
        }
        return try await work()
    }

    private func wake() async throws {
        api.waking = true
        defer { api.waking = false }
        if -lastLease.timeIntervalSinceNow > 2 { try await lease(Self.leaseSeconds) }
        try await waitConnected(12)
    }

    private func waitConnected(_ seconds: Double) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !connected {
            try Task.checkCancellation()
            if Date() > deadline { throw BLEApi.ApiError(message: "OpenHaldex didn't connect, try again") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func refreshStatus() async {
        guard connected else { return }
        do {
            // Not through withController: this poll must not keep Bluetooth awake.
            status = Mock.enabled ? Mock.response("/api/status") : try await api.get("/api/status")
            lastError = nil
        } catch {
            if connected { lastError = error.localizedDescription }
        }
    }

    // Thin wrappers so the simulator can run against canned data.
    func get(_ path: String, query: [String: String] = [:]) async throws -> JSON {
        if Mock.enabled { return Mock.response(path) }
        return try await withController { try await api.get(path, query: query) }
    }

    @discardableResult
    func post(_ path: String, _ body: Any? = nil, query: [String: String] = [:],
              timeout: TimeInterval = 20) async throws -> JSON {
        if Mock.enabled { return JSON(["ok": true]) }
        return try await withController {
            try await api.call("POST", path, query: query, body: body, timeout: timeout)
        }
    }

    func text(_ path: String, query: [String: String] = [:]) async throws -> String {
        if Mock.enabled { return "mock log line 1\nmock log line 2\n" }
        return try await withController { try await api.text(path, query: query) }
    }

    /// Runs a write and reports the outcome as a toast; refreshes status after.
    func perform(_ label: String, _ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                toast = "\(label) ✓"
                await refreshStatus()
            } catch {
                toast = "\(label) failed: \(error.localizedDescription)"
            }
        }
    }

    func setSettings(_ patch: [String: Any], label: String = "Saved") {
        perform(label) { try await self.post("/api/settings", patch) }
    }

    func setMode(_ mode: String) {
        perform("Mode \(mode)") { try await self.post("/api/mode", ["mode": mode]) }
    }
}

/// Canned responses for running the UI in the iOS Simulator (no Bluetooth).
enum Mock {
    static var enabled: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    static func response(_ path: String) -> JSON {
        switch path {
        case "/api/status":
            return JSON([
                "version": "v1.1.4", "mode": "7030", "effectiveMode": "7030", "haldexGeneration": 5,
                "disableController": false, "isStandalone": false, "broadcastOpenHaldexOverCAN": true,
                "disableThrottle": false, "disableSpeed": false, "lockReleaseRatePctPerSec": 50,
                "uptimeMs": 123456, "canviewCaptureMode": false,
                "can": ["ready": true, "chassis": true, "haldex": true, "busFailure": false,
                        "lastChassisMs": 4, "lastHaldexMs": 9],
                "telemetry": ["speed": 42, "rpm": 3100, "throttle": 18.5, "spec": 40, "act": 37,
                              "haldexState": 0, "tempProtection": false, "couplingOpen": false,
                              "speedLimit": false, "inputsMapped": true],
                "experimental": ["enabled": true, "reverseAutoSwitchEnabled": true,
                                 "reverseAutoSwitchMode": "FWD", "haldexThermalProtectionEnabled": true,
                                 "haldexThermalProtectionThresholdC": 90, "haldexThermalProtectionMode": "STOCK",
                                 "haldexClutchTempC": 48, "haldexClutchTempValid": true],
                "logging": ["masterEnabled": true, "enabled": true, "canEnabled": false, "errorEnabled": true,
                            "serialEnabled": true, "debugFirmwareEnabled": false, "debugNetworkEnabled": false,
                            "debugCanEnabled": false],
                "learn": ["active": false, "tableValid": true, "progress": 0, "currentCF": 0],
                "modeTrigger": ["enabled": false, "signal": "", "operator": "EQ", "value": 1, "mode": "5050"],
                "disengageUnderSpeed": ["map": 0, "speed": 0, "throttle": 0, "rpm": 0],
                "power": ["lowPower": false, "sleepEnabled": false],
            ])
        case "/api/curve/speed", "/api/curve/throttle", "/api/curve/rpm":
            return JSON(["count": 4, "points": [["x": 0, "lock": 80], ["x": 40, "lock": 60],
                                                  ["x": 100, "lock": 30], ["x": 160, "lock": 10]]])
        case "/api/map":
            return JSON(["speedBins": [0, 20, 40, 60, 80, 100, 140, 180],
                         "throttleBins": [0, 10, 20, 40, 60, 80, 100],
                         "lockTable": (0..<7).map { t in (0..<8).map { s in max(0, 20 + t * 12 - s * 4) } }])
        case "/api/maps":
            return JSON(["current": "/maps/aggressive.txt", "maps": [["path": "/maps/aggressive.txt", "name": "aggressive"]]])
        case "/api/logs":
            return JSON(["files": [["path": "/logs/sys.log", "size": 2048]]])
        case "/api/wifi":
            return JSON(["ssid": "MMI-Hotspot", "staEnabled": true, "apPasswordSet": false])
        case "/api/presets":
            return JSON(["version": 48879, "active": 2, "custom": false, "presets": [
                ["id": 1, "name": "Street", "mode": "STOCK", "map": "", "mapLoaded": true],
                ["id": 2, "name": "Autocross", "mode": "MAP", "map": "/maps/aggressive.txt", "mapLoaded": true],
                ["id": 3, "name": "Launch", "mode": "5050", "map": "", "mapLoaded": true],
                ["id": 4, "name": "Wet", "mode": "MAP", "map": "/maps/conservative.txt", "mapLoaded": true],
                ["id": 5, "name": "FWD", "mode": "FWD", "map": "", "mapLoaded": true],
            ]])
        case "/api/learn/status":
            return JSON(["active": false, "progress": 0, "tableValid": true, "currentCF": 0])
        default:
            return JSON([:])
        }
    }
}
