import AppIntents
import Foundation

// Siri / Shortcuts / CarPlay voice control. These run in the app's process
// (launched in the background if needed) and talk to the board over the same
// BLE link as the UI, via AppModel.shared.

enum IntentError: LocalizedError {
    case notConnected
    var errorDescription: String? {
        switch self {
        case .notConnected: "OpenHaldex isn't connected. While the engine runs, it needs TT-Engine connected. Otherwise, switch the engine off for about 20 seconds."
        }
    }
}

extension AppModel {
    /// Waits until a request can go out (the app may have just been launched for
    /// Siri): connected, or TT-Engine can wake the controller.
    func waitUntilConnected(seconds: Double = 12) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !connected && !canWake {
            if Date() > deadline { throw IntentError.notConnected }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}

enum HaldexModeChoice: String, AppEnum {
    case stock = "STOCK", fwd = "FWD", m5050 = "5050", m6040 = "6040", m7030 = "7030",
         m8020 = "8020", m9010 = "9010", speed = "SPEED", throttle = "THROTTLE", rpm = "RPM", map = "MAP"

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Haldex Mode"
    static var caseDisplayRepresentations: [HaldexModeChoice: DisplayRepresentation] = [
        .stock: DisplayRepresentation(title: "Off", synonyms: ["Stock", "Factory"]),
        .fwd: DisplayRepresentation(title: "Front-wheel drive", synonyms: ["FWD", "Front"]),
        .m5050: DisplayRepresentation(title: "50/50", synonyms: ["Full lock", "Locked", "Fifty fifty"]),
        .m6040: "60/40",
        .m7030: "70/30",
        .m8020: "80/20",
        .m9010: "90/10",
        .speed: "Speed",
        .throttle: "Throttle",
        .rpm: "RPM",
        .map: "Map",
    ]

    var spoken: String {
        switch self {
        case .stock: "off"
        case .fwd: "front-wheel drive"
        case .m5050: "50/50"
        case .m6040: "60/40"
        case .m7030: "70/30"
        case .m8020: "80/20"
        case .m9010: "90/10"
        case .speed: "speed"
        case .throttle: "throttle"
        case .rpm: "RPM"
        case .map: "map"
        }
    }
}

struct SetHaldexModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Haldex Mode"
    static var description = IntentDescription("Switches the OpenHaldex controller to a mode.")
    static var openAppWhenRun = false

    @Parameter(title: "Mode") var mode: HaldexModeChoice

    static var parameterSummary: some ParameterSummary { Summary("Set Haldex to \(\.$mode)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        try await model.waitUntilConnected()
        try await model.post("/api/mode", ["mode": mode.rawValue])
        await model.refreshStatus()
        return .result(dialog: "Haldex set to \(mode.spoken).")
    }
}

struct PresetEntity: AppEntity {
    let id: Int
    let name: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Preset"
    static var defaultQuery = PresetQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PresetQuery: EntityQuery {
    @MainActor
    func all() async throws -> [PresetEntity] {
        let model = AppModel.shared
        try await model.waitUntilConnected(seconds: 8)
        let j = try await model.get("/api/presets")
        return j["presets"].array.map { PresetEntity(id: $0["id"].intValue, name: $0["name"].stringValue) }
    }

    func entities(for identifiers: [Int]) async throws -> [PresetEntity] {
        try await all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [PresetEntity] { try await all() }
}

struct ApplyPresetIntent: AppIntent {
    static var title: LocalizedStringResource = "Apply Haldex Preset"
    static var description = IntentDescription("Applies one of the presets stored on the OpenHaldex controller.")
    static var openAppWhenRun = false

    @Parameter(title: "Preset") var preset: PresetEntity

    static var parameterSummary: some ParameterSummary { Summary("Apply \(\.$preset)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        try await model.waitUntilConnected()
        let catalog = try await model.get("/api/presets")
        try await model.post("/api/presets/apply", ["id": preset.id, "version": catalog["version"].intValue])
        await model.refreshStatus()
        return .result(dialog: "\(preset.name) applied.")
    }
}

struct HaldexStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Haldex Status"
    static var description = IntentDescription("Reads out the Haldex mode, lock and clutch temperature.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        // Directly or through TT-Engine; give it time after a cold start.
        for _ in 0..<120 where model.api.live == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let l = model.api.live else { throw IntentError.notConnected }
        let mode = HaldexModeChoice(rawValue: l.effectiveMode)?.spoken ?? l.effectiveMode.lowercased()
        var text = "Haldex is in \(mode), \(l.lockActual) percent lock"
        if l.clutchTempValid { text += ", clutch at \(l.clutchTempC) degrees" }
        return .result(dialog: "\(text).")
    }
}

struct OpenHaldexShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SetHaldexModeIntent(), phrases: [
            "Set \(.applicationName) to \(\.$mode)",
            "Switch \(.applicationName) to \(\.$mode)",
            "\(.applicationName) \(\.$mode)",
        ], shortTitle: "Set Mode", systemImageName: "car.rear.and.tire.marks")
        AppShortcut(intent: ApplyPresetIntent(), phrases: [
            "Apply \(\.$preset) in \(.applicationName)",
            "\(.applicationName) preset \(\.$preset)",
            "Apply \(.applicationName) preset",
        ], shortTitle: "Apply Preset", systemImageName: "slider.horizontal.3")
        AppShortcut(intent: HaldexStatusIntent(), phrases: [
            "\(.applicationName) status",
            "How is \(.applicationName)",
            "Check \(.applicationName)",
        ], shortTitle: "Haldex Status", systemImageName: "gauge.with.dots.needle.33percent")
    }
}
