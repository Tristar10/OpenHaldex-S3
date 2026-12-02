import AudioToolbox
import Combine
import SwiftUI
import UIKit

/// Session peaks and threshold alerts over both boards' live data. Fed by the
/// BLE notifications (OpenHaldex 5 Hz, TT-Engine 10 Hz), so it runs whether or
/// not a screen showing it is open.
@MainActor
final class SessionMonitor: ObservableObject {
    struct Peak: Equatable {
        var value: Double
        var atRpm: Int?
        var at: Date
    }

    enum Metric: String, CaseIterable, Identifiable {
        case hp, torque, boost, rpm, speed, lock, worstKnock, coolant, oil, intake, clutch, brake
        var id: String { rawValue }
        var title: String {
            switch self {
            case .hp: "Est. power"
            case .torque: "Torque"
            case .boost: "Boost"
            case .rpm: "RPM"
            case .speed: "Speed"
            case .lock: "Haldex lock"
            case .worstKnock: "Worst knock retard"
            case .coolant: "Coolant"
            case .oil: "Oil temp"
            case .intake: "Intake temp"
            case .clutch: "Clutch temp"
            case .brake: "Brake pressure"
            }
        }
        /// Knock is "worse" when more negative; everything else peaks high.
        var lowIsPeak: Bool { self == .worstKnock }
        func format(_ v: Double) -> String {
            switch self {
            case .hp: String(format: "%.0f hp", v)
            case .torque: String(format: "%.0f Nm", v)
            case .boost: String(format: "%+.2f bar", v)
            case .rpm: String(format: "%.0f", v)
            case .speed: String(format: "%.0f km/h", v)
            case .lock: String(format: "%.0f %%", v)
            case .worstKnock: String(format: "%.1f°", v)
            case .coolant, .oil, .intake, .clutch: String(format: "%.0f °C", v)
            case .brake: String(format: "%.0f bar", v)
            }
        }
    }

    @Published private(set) var peaks: [Metric: Peak] = [:]
    @Published private(set) var since = Date()
    @Published private(set) var activeAlerts: [String] = []

    // Alert settings (persisted).
    @AppStorage("alerts.enabled") var alertsEnabled = true
    @AppStorage("alerts.sound") var alertSound = true
    @AppStorage("alerts.coolantC") var coolantLimit = 110.0
    @AppStorage("alerts.oilC") var oilLimit = 135.0
    @AppStorage("alerts.intakeC") var intakeLimit = 65.0
    @AppStorage("alerts.knockDeg") var knockLimit = -3.0
    @AppStorage("alerts.boostBar") var boostLimit = 0.0  // 0 = off
    @AppStorage("alerts.rpm") var rpmLimit = 0.0         // 0 = off (shift light)
    @AppStorage("alerts.clutchProtect") var alertClutchProtect = true
    @AppStorage("alerts.canFail") var alertCanFail = true
    @AppStorage("alerts.engineLost") var alertEngineLost = false

    private var subs = Set<AnyCancellable>()
    private weak var api: BLEApi?
    private weak var engine: EngineLink?
    private var lastFired: [String: Date] = [:]
    private var engineWasFresh = false
    private let haptic = UINotificationFeedbackGenerator()
    private var toast: ((String) -> Void)?

    func attach(api: BLEApi, engine: EngineLink, toast: @escaping (String) -> Void) {
        self.api = api
        self.engine = engine
        self.toast = toast
        api.$live.sink { [weak self] l in self?.update(live: l, eng: self?.engine?.status) }.store(in: &subs)
        engine.$status.sink { [weak self] e in self?.update(live: self?.api?.live, eng: e) }.store(in: &subs)
    }

    func reset() {
        peaks = [:]
        since = Date()
    }

    private func update(live l: LiveStatus?, eng e: EngineStatus?) {
        let fresh = e?.powertrainFresh == true
        let rpm = fresh ? e?.rpm : l.map(\.rpm)
        func note(_ m: Metric, _ v: Double?) {
            guard let v else { return }
            if let p = peaks[m], m.lowIsPeak ? v >= p.value : v <= p.value { return }
            peaks[m] = Peak(value: v, atRpm: rpm, at: Date())
        }
        if fresh, let e {
            note(.hp, e.estHp.map(Double.init))
            note(.torque, e.torqueNm.map(Double.init))
            note(.boost, e.boostMbar.map { Double($0) / 1000 })
            note(.rpm, e.rpm.map(Double.init))
            note(.worstKnock, e.worstKnockDeg)
            note(.coolant, e.coolantC.map(Double.init))
            note(.oil, e.oilC.map(Double.init))
            note(.intake, e.intakeC.map(Double.init))
        }
        if let l {
            if !fresh, l.rpm > 0 { note(.rpm, Double(l.rpm)) }
            note(.speed, Double(l.speedKmh))
            note(.lock, Double(l.lockActual))
            if l.clutchTempValid { note(.clutch, Double(l.clutchTempC)) }
            note(.brake, l.brakeBar)
        }
        checkAlerts(l, fresh ? e : nil, engineFreshNow: fresh)
    }

    private func checkAlerts(_ l: LiveStatus?, _ e: EngineStatus?, engineFreshNow: Bool) {
        guard alertsEnabled else { activeAlerts = []; return }
        var now: [String] = []
        if let e {
            if let c = e.coolantC, Double(c) >= coolantLimit { now.append("Coolant \(c) °C") }
            if let o = e.oilC, Double(o) >= oilLimit { now.append("Oil \(o) °C") }
            if let i = e.intakeC, Double(i) >= intakeLimit { now.append("Intake \(i) °C") }
            if let k = e.worstKnockDeg, k <= knockLimit { now.append(String(format: "Knock %.1f°", k)) }
            if boostLimit > 0, let b = e.boostMbar, Double(b) / 1000 >= boostLimit {
                now.append(String(format: "Boost %+.2f bar", Double(b) / 1000))
            }
        }
        let rpm = e?.rpm ?? l?.rpm
        if rpmLimit > 0, let r = rpm, Double(r) >= rpmLimit { now.append("Shift \(r) rpm") }
        if let l {
            if alertClutchProtect && l.tempProtection { now.append("Haldex temp protection") }
            if alertCanFail && l.busFailure { now.append("CAN bus failure") }
        }
        if alertEngineLost && engineWasFresh && !engineFreshNow { now.append("Engine data lost") }
        engineWasFresh = engineFreshNow

        activeAlerts = now
        let t = Date()
        for a in now {
            let key = String(a.prefix(while: { !$0.isNumber && $0 != "+" && $0 != "-" }))
            if let last = lastFired[key], t.timeIntervalSince(last) < 15 { continue }
            lastFired[key] = t
            haptic.notificationOccurred(.warning)
            if alertSound { AudioServicesPlaySystemSound(key.hasPrefix("Shift") ? 1057 : 1005) }
            toast?("⚠︎ \(a)")
        }
    }
}

struct PeaksView: View {
    @EnvironmentObject var monitor: SessionMonitor

    var body: some View {
        ThemedList {
            Section {
                ForEach(SessionMonitor.Metric.allCases) { m in
                    HStack {
                        Text(m.title)
                        Spacer()
                        if let p = monitor.peaks[m] {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(m.format(p.value)).monospacedDigit().foregroundStyle(Theme.cyan)
                                Text(detail(p)).font(.caption2).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Since \(monitor.since.formatted(date: .omitted, time: .shortened)). Engine values only count while TT-Engine has fresh powertrain data. Power is estimated from ECU torque × rpm.")
            }
            Button("Reset peaks", role: .destructive) { monitor.reset() }
        }
        .navigationTitle("Session peaks")
    }

    private func detail(_ p: SessionMonitor.Peak) -> String {
        let time = p.at.formatted(date: .omitted, time: .shortened)
        return p.atRpm.map { "at \($0) rpm · \(time)" } ?? time
    }
}

struct AlertsView: View {
    @EnvironmentObject var monitor: SessionMonitor

    var body: some View {
        ThemedForm {
            Section {
                Toggle("Alerts on", isOn: $monitor.alertsEnabled)
                Toggle("Sound", isOn: $monitor.alertSound)
            } footer: {
                Text("Vibrates, plays a sound and shows a banner, at most every 15 s per alert. Works while the app is open (including the dashboard).")
            }
            ThemedSection("Engine (TT-Engine)") {
                stepper("Coolant", $monitor.coolantLimit, 90...130, 1, "°C")
                stepper("Oil temp", $monitor.oilLimit, 100...160, 1, "°C")
                stepper("Intake temp", $monitor.intakeLimit, 30...90, 1, "°C")
                stepper("Knock retard", $monitor.knockLimit, -10 ... -0.5, 0.5, "°")
                stepper("Boost over", $monitor.boostLimit, 0...3, 0.05, "bar", offAtZero: true)
                stepper("Shift light", $monitor.rpmLimit, 0...7500, 100, "rpm", offAtZero: true)
                Toggle("Engine data lost", isOn: $monitor.alertEngineLost)
            }
            ThemedSection("Haldex") {
                Toggle("Temperature protection", isOn: $monitor.alertClutchProtect)
                Toggle("CAN bus failure", isOn: $monitor.alertCanFail)
            }
            if !monitor.activeAlerts.isEmpty {
                ThemedSection("Active now") {
                    ForEach(monitor.activeAlerts, id: \.self) { Text($0).foregroundStyle(Theme.pink) }
                }
            }
        }
        .navigationTitle("Alerts")
    }

    private func stepper(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double,
                         _ unit: String, offAtZero: Bool = false) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack {
                Text(label)
                Spacer()
                Text(offAtZero && value.wrappedValue == 0 ? "off"
                     : (step < 1 ? String(format: "%.2f %@", value.wrappedValue, unit)
                                 : String(format: "%.0f %@", value.wrappedValue, unit)))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}
