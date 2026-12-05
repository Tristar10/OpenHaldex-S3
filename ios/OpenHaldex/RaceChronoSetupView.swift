import SwiftUI
import UIKit

/// Copy-paste reference for setting up RaceChrono's CAN-Bus channels on the
/// TT-Engine BLE device (0001-0004 as in docs/RACECHRONO_BLE.md, forwarded from
/// OpenHaldex; 0005/0006 are TT-Engine only).
struct RaceChronoSetupView: View {
    struct Channel: Identifiable {
        let name: String
        let unit: String
        let equation: String
        var id: String { name }
    }

    struct Packet: Identifiable {
        let pid: UInt32
        let title: String
        let channels: [Channel]
        var id: UInt32 { pid }
        var hex: String { String(format: "0x%08X", pid) }
        var decimal: String { String(pid) }
    }

    private let packets: [Packet] = [
        Packet(pid: 0xFFFF_0001, title: "Haldex & engine", channels: [
            Channel(name: "Haldex mode", unit: "number", equation: "H"),
            Channel(name: "Haldex lock requested", unit: "%", equation: "F"),
            Channel(name: "Haldex lock actual", unit: "%", equation: "G"),
            Channel(name: "Vehicle speed", unit: "km/h", equation: "bytesToUint(raw, 0, 2) / 100.0"),
            Channel(name: "Engine speed", unit: "rpm", equation: "bytesToUint(raw, 2, 2)"),
            Channel(name: "Accelerator", unit: "%", equation: "E * 100.0 / 255.0"),
        ]),
        Packet(pid: 0xFFFF_0002, title: "Chassis", channels: [
            Channel(name: "Steering angle (right +)", unit: "deg", equation: "bytesToInt(raw, 0, 2) / 10.0"),
            Channel(name: "Brake pressure", unit: "bar", equation: "bytesToInt(raw, 2, 2) / 10.0"),
            Channel(name: "Haldex clutch temp", unit: "°C", equation: "bytesToInt(raw, 4, 2)"),
            Channel(name: "Gear", unit: "number", equation: "G"),
            Channel(name: "ABS active", unit: "0/1", equation: "bitsToUint(raw, 56, 1)"),
            Channel(name: "ESP active", unit: "0/1", equation: "bitsToUint(raw, 57, 1)"),
            Channel(name: "EDS active", unit: "0/1", equation: "bitsToUint(raw, 58, 1)"),
            Channel(name: "Reverse", unit: "0/1", equation: "bitsToUint(raw, 59, 1)"),
        ]),
        Packet(pid: 0xFFFF_0003, title: "Wheel speeds", channels: [
            Channel(name: "Wheel speed FL", unit: "km/h", equation: "bytesToUint(raw, 0, 2) / 100.0"),
            Channel(name: "Wheel speed FR", unit: "km/h", equation: "bytesToUint(raw, 2, 2) / 100.0"),
            Channel(name: "Wheel speed RL", unit: "km/h", equation: "bytesToUint(raw, 4, 2) / 100.0"),
            Channel(name: "Wheel speed RR", unit: "km/h", equation: "bytesToUint(raw, 6, 2) / 100.0"),
        ]),
        Packet(pid: 0xFFFF_0004, title: "Engine", channels: [
            Channel(name: "Coolant temp", unit: "°C", equation: "A - 40"),
            Channel(name: "Oil temp", unit: "°C", equation: "B - 40"),
            Channel(name: "Intake air temp", unit: "°C", equation: "C - 40"),
            Channel(name: "Gearbox temp", unit: "°C", equation: "D - 40"),
            Channel(name: "Boost (pressure channel)", unit: "kPa", equation: "E * 2"),
            Channel(name: "Gearbox input torque (DSG, not engine torque)", unit: "Nm", equation: "bytesToInt(raw, 6, 2)"),
        ]),
        Packet(pid: 0xFFFF_0005, title: "Engine (TT-Engine only)", channels: [
            Channel(name: "Engine torque", unit: "Nm", equation: "bytesToInt(raw, 0, 2)"),
            Channel(name: "Boost incl. vacuum (TT-Engine v0.1.25+)", unit: "kPa", equation: "bytesToInt(raw, 2, 2) * 0.1"),
            Channel(name: "Relative MAP", unit: "mbar", equation: "bytesToUint(raw, 4, 2)"),
            Channel(name: "Boost (0 and up only)", unit: "kPa", equation: "G * 2"),
            Channel(name: "Selector (5 P, 6 R, 7 N, 8 D, 9 S)", unit: "number", equation: "bitsToUint(raw, 60, 4)"),
        ]),
        Packet(pid: 0xFFFF_0006, title: "Ignition (TT-Engine only)", channels: [
            Channel(name: "Ignition timing", unit: "deg", equation: "bytesToInt(raw, 0, 2) * 0.01"),
            Channel(name: "Knock retard cyl 1", unit: "deg", equation: "bytesToInt(raw, 2, 1) * 0.1"),
            Channel(name: "Knock retard cyl 2", unit: "deg", equation: "bytesToInt(raw, 3, 1) * 0.1"),
            Channel(name: "Knock retard cyl 3", unit: "deg", equation: "bytesToInt(raw, 4, 1) * 0.1"),
            Channel(name: "Knock retard cyl 4", unit: "deg", equation: "bytesToInt(raw, 5, 1) * 0.1"),
            Channel(name: "Worst knock retard", unit: "deg", equation: "bytesToInt(raw, 6, 1) * 0.1"),
        ]),
    ]

    @State private var copied: String?

    var body: some View {
        ThemedList {
            Section {
                Text("In RaceChrono (Pro): Settings → Add other device → RaceChrono DIY → Bluetooth LE → CAN-Bus → TT-Engine. Then in your vehicle profile → CAN-Bus channels → Add: enter the PID, pick the closest channel type, paste the equation. RaceChrono's pressure channels take kPa and convert to psi or bar using its own unit setting, so the boost equations give kPa; don't convert to psi in the equation. TT-Engine forwards OpenHaldex's 0xFFFF0001–0004 and adds 0005 (engine torque) and 0006 (timing, knock), which exist only on TT-Engine. Engine torque is 0005 bytes 0–1; 0004 bytes 6–7 is the gearbox's input torque.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(packets) { packet in
                Section {
                    copyRow("PID (hex)", packet.hex)
                    copyRow("PID (decimal)", packet.decimal)
                    ForEach(packet.channels) { ch in
                        Button { copy(ch.equation) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(ch.name).foregroundStyle(.primary)
                                    Spacer()
                                    Text(ch.unit).font(.caption).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Text(ch.equation).font(.caption.monospaced()).foregroundStyle(Theme.cyan)
                                    Spacer()
                                    Image(systemName: copied == ch.equation ? "checkmark" : "doc.on.doc")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    SectionTitle(packet.title)
                }
            }
            ThemedSection("Mode numbers") {
                Text("0 Off · 1 FWD · 2 50:50 · 3 60:40 · 4 70:30 · 5 80:20 · 6 90:10 · 7 Speed · 8 Throttle · 9 Map · 10 RPM · 11 Manual (MMI lock slider)")
                    .font(.footnote)
            }
        }
        .navigationTitle("RaceChrono setup")
    }

    private func copyRow(_ label: String, _ value: String) -> some View {
        Button { copy(value) } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                Text(value).font(.callout.monospaced()).foregroundStyle(.secondary)
                Image(systemName: copied == value ? "checkmark" : "doc.on.doc").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func copy(_ s: String) {
        UIPasteboard.general.string = s
        copied = s
    }
}
