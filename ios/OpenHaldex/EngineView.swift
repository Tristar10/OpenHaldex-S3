import SwiftUI

/// Live powertrain data from the TT-Engine board (separate BLE peripheral).
struct EngineView: View {
    @EnvironmentObject var engine: EngineLink

    private var s: EngineStatus? { engine.status }
    @State private var peakHp = 0

    var body: some View {
        ThemedList {
            Section {
                HStack {
                    Text("TT-Engine board")
                    Spacer()
                    Text(stateText).foregroundStyle(engine.state == .ready ? Theme.cyan : .secondary)
                }
                if engine.state == .ready, let s, !s.powertrainFresh {
                    Text("Connected, but no fresh powertrain frames. Check the board's CAN tap.")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if let s {
                Section { EngineCard(status: s) }
                ThemedSection("Torque") {
                    ValueRow("Actual", nm(s.torqueNm))
                    ValueRow("Requested", nm(s.torqueReqNm))
                    ValueRow("Estimated power", s.estHp.map { "\($0) hp (\(Int((Double($0) * 1.01387).rounded())) PS)" } ?? "—")
                    ValueRow("Peak this session", peakHp > 0 ? "\(peakHp) hp" : "—")
                }
                ThemedSection("Pressures") {
                    ValueRow("Boost", s.boostMbar.map { String(format: "%+.2f bar", Double($0) / 1000) } ?? "—")
                    ValueRow("Relative MAP", s.mapRelMbar.map { "\($0) mbar" } ?? "—")
                }
                ThemedSection("Temperatures") {
                    ValueRow("Coolant", deg(s.coolantC))
                    ValueRow("Oil", deg(s.oilC))
                    ValueRow("Intake", deg(s.intakeC))
                }
                ThemedSection("Ignition (OBD)") {
                    ValueRow("Timing", s.timingDeg.map { String(format: "%.2f°", $0) } ?? "—")
                    ForEach(0..<4, id: \.self) { i in
                        ValueRow("Knock retard cyl \(i + 1)", s.knockDeg[i].map { String(format: "%.1f°", $0) } ?? "—")
                    }
                }
                ThemedSection("Driver") {
                    ValueRow("Pedal", s.pedalPct.map { String(format: "%.1f %%", $0) } ?? "—")
                    ValueRow("Gear", s.gearText ?? "—")
                    ValueRow("Gear / selector (raw)", "\(s.gearRaw.map(String.init) ?? "—") / \(s.selector.map(String.init) ?? "—")")
                }
                ThemedSection("Board") {
                    flag("Ignition", s.ignitionKnown ? (s.ignitionOn ? "On" : "Off") : "Not on this bus", s.ignitionOn)
                    flag("OpenHaldex ESP-NOW", s.espNowLink ? "Receiving" : "No data", s.espNowLink)
                    flag("Cockpit (MMI)", s.cockpitLink ? "Linked" : "Not linked", s.cockpitLink)
                    ValueRow("Powertrain frames/s", s.framesPerSec.map(String.init) ?? "—")
                    ValueRow("RPM frame age", s.rpmAgeMs.map { "\($0) ms" } ?? "—")
                    ValueRow("Uptime", s.uptimeS.map { "\($0 / 60) min \($0 % 60) s" } ?? "—")
                }
            } else {
                Section {
                    Text("The app looks for the TT-Engine powertrain board alongside the OpenHaldex controller. It can share the link with RaceChrono.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            ThemedSection("TT-Engine board") {
                NavigationLink { EngineWifiView() } label: { Label("Cockpit hotspot", systemImage: "wifi") }
                NavigationLink { EngineLiveView() } label: { Label("Live values (min/max)", systemImage: "gauge.with.dots.needle.67percent") }
                NavigationLink { EngineEventsView() } label: { Label("Signal events", systemImage: "list.bullet.rectangle") }
                NavigationLink { EngineSniffView() } label: { Label("Listen 15 s", systemImage: "antenna.radiowaves.left.and.right") }
                NavigationLink { EngineUdsView() } label: { Label("ECU over OBD (UDS)", systemImage: "cpu") }
                NavigationLink { EngineStatusView() } label: { Label("Board status", systemImage: "info.circle") }
                if engine.state == .ready && !engine.apiReady {
                    Text("This TT-Engine firmware has no settings API (v0.1.3+ needed).").font(.footnote).foregroundStyle(.orange)
                }
                Button("Reconnect") { engine.reconnect() }
            }
        }
        .navigationTitle("Engine")
        .onChange(of: engine.status?.estHp) { _, hp in
            if let hp, engine.status?.powertrainFresh == true { peakHp = max(peakHp, hp) }
        }
    }

    private var stateText: String {
        switch engine.state {
        case .off: "Bluetooth off"
        case .scanning: "Searching…"
        case .connecting: "Connecting…"
        case .ready: engine.deviceName
        }
    }

    private func nm(_ v: Int?) -> String { v.map { "\($0) Nm" } ?? "—" }
    private func deg(_ v: Int?) -> String { v.map { "\($0) °C" } ?? "—" }

    private func flag(_ label: String, _ value: String, _ ok: Bool) -> some View {
        HStack {
            Text(label)
            Spacer()
            Circle().fill(ok ? Theme.cyan : Color.white.opacity(0.2)).frame(width: 8, height: 8)
            Text(value).foregroundStyle(.secondary)
        }
    }
}

/// Compact gauge row: RPM, boost, torque, then the three temperatures.
struct EngineCard: View {
    let status: EngineStatus

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                big(status.rpm.map(String.init) ?? "—", "RPM", Theme.ice)
                big(status.boostMbar.map { String(format: "%+.2f", Double($0) / 1000) } ?? "—", "BOOST BAR",
                    (status.boostMbar ?? 0) > 0 ? Theme.cyan : Theme.ice)
                big(status.torqueNm.map(String.init) ?? "—", "TORQUE NM", Theme.pink)
                big(status.gearText ?? "—", "GEAR", Theme.cyan)
            }
            HStack {
                small(status.coolantC, "COOLANT")
                small(status.oilC, "OIL")
                small(status.intakeC, "INTAKE")
                VStack(spacing: 2) {
                    Text(status.estHp.map(String.init) ?? "—")
                        .font(.callout.monospacedDigit().weight(.bold)).foregroundStyle(Theme.pink)
                    Text("EST HP").font(.caption2.bold()).tracking(1).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            if let t = status.timingDeg {
                HStack {
                    pair(String(format: "%.1f°", t), "TIMING", Theme.ice)
                    let k = status.worstKnockDeg
                    pair(k.map { String(format: "%.1f°", $0) } ?? "—", "WORST KNOCK",
                         (k ?? 0) <= -2 ? Theme.pink : ((k ?? 0) < 0 ? .orange : Theme.cyan))
                    pair(status.knockDeg.map { $0.map { String(format: "%.1f", $0) } ?? "—" }.joined(separator: " "),
                         "CYL 1-4", .secondary)
                }
            }
        }
        .padding(.vertical, 6)
        .opacity(status.powertrainFresh ? 1 : 0.45)
    }

    private func pair(_ v: String, _ l: String, _ c: Color) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.callout.monospacedDigit().weight(.bold)).foregroundStyle(c)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(l).font(.caption2.bold()).tracking(1).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func big(_ v: String, _ l: String, _ c: Color) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.system(size: 30, weight: .heavy, design: .rounded).monospacedDigit()).foregroundStyle(c)
                .minimumScaleFactor(0.6).lineLimit(1)
            Text(l).font(.caption2.bold()).tracking(1).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func small(_ v: Int?, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v.map { "\($0)°" } ?? "—").font(.callout.monospacedDigit().weight(.bold))
            Text(l).font(.caption2.bold()).tracking(1).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
