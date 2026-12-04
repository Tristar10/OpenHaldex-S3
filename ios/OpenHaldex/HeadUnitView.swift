import SwiftUI

/// What the head unit (tt-zoom tele33+) itself sees: both senders' link stats
/// and every channel it currently holds. The OpenHaldex board asks the head
/// unit with "TTQ1" while this screen polls /api/mmi/hu, and relays the reply.
struct HeadUnitView: View {
    @EnvironmentObject var model: AppModel
    @State private var data = JSON(nil)
    @State private var error: String?

    private var hu: JSON { data["hu"] }

    static let channelNames: [Int: String] = [
        1: "RPM", 2: "Speed", 3: "Pedal %", 4: "DSG torque", 5: "Coolant", 6: "Oil temp", 7: "Intake",
        8: "Boost kPa", 10: "Lock target", 11: "Lock actual", 12: "Mode", 13: "Gear", 16: "DSG temp",
        18: "Oil bar", 19: "Clutch temp", 20: "Steering", 21: "Brake bar", 22: "Preset", 23: "Manual lock",
        24: "DSG launch", 25: "Launch state", 26: "Launch s", 30: "Engine torque", 31: "Selector", 32: "Timing °", 33: "Worst knock °",
        60: "Uptime", 61: "RSSI", 62: "Sent",
    ]

    var body: some View {
        ThemedList {
            Section {
                if let error {
                    Text(error).font(.footnote).foregroundStyle(Theme.pink)
                } else if hu.isNull {
                    Text("Waiting for the head unit… It needs the link up and tt-zoom tele33 or newer.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ValueRow("Reply age", "\(data["ageMs"].intValue) ms")
                    ValueRow("Receiver port", hu["port"].display)
                    ValueRow("Head unit uptime", "\(hu["up"].intValue / 60000) min")
                    ValueRow("Bad datagrams", hu["bad"].display)
                }
            }
            ForEach(hu["senders"].array.indices, id: \.self) { i in
                let s = hu["senders"][i]
                ThemedSection(s["slot"].intValue == 0 ? "OpenHaldex (key \(s["key"].intValue))" : "TT-Engine (key \(s["key"].intValue))") {
                    ValueRow("From", "\(s["ip"].stringValue):\(s["port"].intValue)")
                    ValueRow("Received / lost", "\(s["rx"].intValue) / \(s["lost"].intValue)")
                    ValueRow("Rate", "\(s["hz"].display) Hz")
                    ValueRow("Last seen", "\(s["age"].intValue) ms ago")
                    ValueRow("Seq / flags", "\(s["seq"].intValue) / \(s["flags"].intValue)")
                }
            }
            if !hu["ch"].array.isEmpty {
                ThemedSection("Channels held") {
                    ForEach(hu["ch"].array.indices, id: \.self) { i in
                        let c = hu["ch"][i]
                        let id = c[0].intValue
                        HStack {
                            Text("\(id)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 26, alignment: .leading)
                            Text(Self.channelNames[id] ?? "ch \(id)").font(.callout)
                            Text(c[1].intValue == 0 ? "OH" : "ENG").font(.caption2.bold())
                                .foregroundStyle(c[1].intValue == 0 ? Theme.cyan : Theme.pink)
                            Spacer()
                            Text(String(format: "%.2f", c[2].doubleValue / 1000)).font(.callout.monospacedDigit().weight(.semibold))
                            Text("\(c[3].intValue) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 60, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .navigationTitle("Head unit")
        .task {
            while !Task.isCancelled {
                do {
                    data = try await model.get("/api/mmi/hu")
                    error = nil
                } catch {
                    self.error = "Couldn't read head-unit stats: \(error.localizedDescription)"
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}
