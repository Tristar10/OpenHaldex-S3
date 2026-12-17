import SwiftUI

// Settings and tools for the TT-Engine powertrain board, over its BLE JSON API
// (mqbtelemetryreader v0.1.3+). The board has no web page or AP any more.

/// Gives the TT-Engine board the MMI hotspot credentials.
struct EngineWifiView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: EngineLink
    @State private var ssid = ""
    @State private var password = ""
    @State private var wifi = JSON(nil)
    @State private var message: String?
    @State private var saving = false

    var body: some View {
        ThemedForm {
            Section {
                TextField("Hotspot name (SSID)", text: $ssid)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password)
                Button(saving ? "Saving…" : "Save and join") { save() }
                    .disabled(ssid.isEmpty || saving || !engine.apiReady)
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("Stored on the TT-Engine board. The name is filled in from the OpenHaldex controller when it knows one; the password is never read back from either board, so type it here.")
            }
            ThemedSection("Cockpit link") {
                ValueRow("Hotspot", mmi["ssid"].stringValue.isEmpty ? "not set" : mmi["ssid"].stringValue)
                ValueRow("Joined", mmi["staConnected"].boolValue ? "yes" : "no")
                ValueRow("Head unit link", mmi["linked"].boolValue ? "up" : "down")
                ForEach(extraKeys, id: \.self) { k in ValueRow(k, mmi[k].display) }
            }
        }
        .navigationTitle("TT-Engine hotspot")
        .task {
            if ssid.isEmpty, let j = try? await model.get("/api/wifi") { ssid = j["ssid"].stringValue }
            while !Task.isCancelled {
                if let j = try? await engine.get("/api/wifi") {
                    wifi = j
                    if ssid.isEmpty { ssid = (j["mmi"].dict.isEmpty ? j : j["mmi"])["ssid"].stringValue }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// Firmware v0.1.15 nests the link status under "mmi"; older builds had it at the top.
    private var mmi: JSON { wifi["mmi"].dict.isEmpty ? wifi : wifi["mmi"] }

    private var extraKeys: [String] {
        mmi.keys.filter { !["ssid", "staConnected", "linked", "pass", "password"].contains($0) && mmi[$0].dict.isEmpty }
    }

    private func save() {
        saving = true
        Task {
            do {
                _ = try await engine.call("POST", "/api/wifi", body: ["ssid": ssid, "pass": password, "target": ""])
                message = "Saved. The board is joining \(ssid)."
                password = ""
            } catch {
                message = "Failed: \(error.localizedDescription)"
            }
            saving = false
        }
    }
}

/// Every field of the board's /api/status, grouped by section.
struct EngineStatusView: View {
    @EnvironmentObject var engine: EngineLink
    @State private var status = JSON(nil)
    @State private var error: String?

    var body: some View {
        ThemedList {
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.pink) }
            let scalars = status.keys.filter { status[$0].dict.isEmpty }
            if !scalars.isEmpty {
                Section { ForEach(scalars, id: \.self) { k in ValueRow(k, status[k].display) } }
            }
            ForEach(status.keys.filter { !status[$0].dict.isEmpty }, id: \.self) { group in
                ThemedSection(group) {
                    ForEach(status[group].keys, id: \.self) { k in ValueRow(k, status[group][k].display) }
                }
            }
        }
        .navigationTitle("TT-Engine status")
        .task {
            while !Task.isCancelled {
                do {
                    status = try await engine.get("/api/status")
                    error = nil
                } catch {
                    self.error = error.localizedDescription
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}

/// "Listen 15 s": every CAN ID the board hears, with rate and last bytes.
struct EngineSniffView: View {
    @EnvironmentObject var engine: EngineLink
    @State private var result = JSON(nil)
    @State private var running = false
    @State private var startedAt = Date()
    @State private var error: String?
    private let seconds = 15

    private var rows: [JSON] {
        if !result.array.isEmpty { return result.array }
        for k in ["ids", "frames", "messages"] where !result[k].array.isEmpty { return result[k].array }
        return result.keys.lazy.map { result[$0].array }.first { !$0.isEmpty } ?? []
    }

    var body: some View {
        ThemedList {
            Section {
                Button(running ? "Listening…" : "Listen \(seconds) s") { listen() }
                    .disabled(running || !engine.apiReady)
                if running {
                    TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                        ProgressView(value: min(tl.date.timeIntervalSince(startedAt), Double(seconds)), total: Double(seconds))
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(Theme.pink) }
            } footer: {
                Text("The TT-Engine board records every frame on its powertrain bus for \(seconds) s. Live engine values pause while it listens.")
            }
            let stats = result.keys.filter { result[$0].dict.isEmpty && result[$0].array.isEmpty }
            if !stats.isEmpty {
                ThemedSection("Bus") { ForEach(stats, id: \.self) { k in ValueRow(k, result[k].display) } }
            }
            if !rows.isEmpty {
                ThemedSection("\(rows.count) CAN IDs") {
                    ForEach(rows.indices, id: \.self) { i in row(rows[i]) }
                }
            }
        }
        .navigationTitle("Powertrain CAN")
    }

    private func row(_ r: JSON) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(idText(r)).font(.callout.monospaced().weight(.bold)).foregroundStyle(Theme.cyan)
                .frame(width: 70, alignment: .leading)
            Text(bytesText(r)).font(.caption.monospaced()).foregroundStyle(Theme.ice)
            Spacer()
            Text(r["hz"].double.map { String(format: "%.0f Hz", $0) } ?? "").font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func idText(_ r: JSON) -> String {
        let id = r["id"]
        if let s = id.raw as? String { return s.hasPrefix("0x") ? s : "0x" + s }
        return String(format: "0x%03X", id.intValue)
    }

    private func bytesText(_ r: JSON) -> String {
        for k in ["data", "bytes", "last"] {
            let v = r[k]
            if let s = v.raw as? String { return s }
            if !v.array.isEmpty { return v.array.map { String(format: "%02X", $0.intValue) }.joined(separator: " ") }
        }
        return ""
    }

    private func listen() {
        running = true
        error = nil
        startedAt = Date()
        Task {
            do {
                result = try await engine.call("POST", "/api/sniff", query: ["s": "\(seconds)"],
                                               timeout: TimeInterval(seconds + 15))
            } catch {
                self.error = error.localizedDescription
            }
            running = false
        }
    }
}

/// Signal-change log the board keeps on its own (gear, selector, KL15, …):
/// records shifting tests with nobody watching.
struct EngineEventsView: View {
    @EnvironmentObject var engine: EngineLink
    @State private var data = JSON(nil)
    @State private var fetchedAt = Date()
    @State private var error: String?
    @State private var confirmClear = false

    private var events: [JSON] { data["events"].array.reversed() }

    var body: some View {
        ThemedList {
            Section {
                ValueRow("Recorded", "\(data["total"].intValue) (last \(data["events"].array.count) kept)")
                if let error { Text(error).font(.footnote).foregroundStyle(Theme.pink) }
                Button("Clear log and min/max", role: .destructive) { confirmClear = true }
                    .disabled(!engine.apiReady)
            } footer: {
                Text("gear = GE_Zielgang (0 P/N, 1-7, 8 R) · ge_selector = GE_Fahrstufe (5 P, 6 R, 7 N, 8 D, 9 S) · mo_actual_gear = MO_Istgang · mo_target_gear = MO_Sollgang · mo_gear_pos = MO_Gangposition · kl15 = ignition")
            }
            ThemedSection("Newest first") {
                TimelineView(.periodic(from: .now, by: 1)) { tl in
                    ForEach(events.indices, id: \.self) { i in row(events[i], now: tl.date) }
                }
            }
        }
        .navigationTitle("Signal events")
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .confirmationDialog("Clear the event log and the min/max values on the TT-Engine board?",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                Task {
                    _ = try? await engine.call("POST", "/api/events/clear")
                    await load()
                }
            }
        }
    }

    private func load() async {
        do {
            data = try await engine.get("/api/events")
            fetchedAt = Date()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func row(_ e: JSON, now: Date) -> some View {
        let key = e["key"].stringValue
        let from = e["from"].isNull ? nil : label(key, e["from"])
        return HStack(alignment: .firstTextBaseline) {
            Text(key).font(.callout.monospaced().weight(.semibold)).foregroundStyle(Theme.cyan)
            Spacer()
            Text((from.map { "\($0) → " } ?? "") + label(key, e["to"]))
                .font(.callout.monospacedDigit().weight(.bold))
            Text(ago(e, now: now)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
    }

    private func label(_ key: String, _ v: JSON) -> String {
        if key == "gear", let n = v.int {
            if n == 0 { return "P/N" }
            if n == 8 { return "R" }
        }
        if key == "ge_selector", let n = v.int {
            let names = [5: "P", 6: "R", 7: "N", 8: "D", 9: "S", 14: "M"]
            if let s = names[n] { return "\(s)(\(n))" }
        }
        return v.display
    }

    /// Board uptime at fetch minus the event's uptime, plus time since fetch.
    private func ago(_ e: JSON, now: Date) -> String {
        let s = Double(data["uptimeMs"].intValue - e["ms"].intValue) / 1000 + now.timeIntervalSince(fetchedAt)
        if s < 60 { return String(format: "%.0f s", max(0, s)) }
        if s < 3600 { return String(format: "%.0f min", s / 60) }
        return String(format: "%.1f h", s / 3600)
    }
}

/// /api/live with min/max columns (peak boost etc.).
struct EngineLiveView: View {
    @EnvironmentObject var engine: EngineLink
    @State private var data = JSON(nil)
    @State private var error: String?

    private var values: JSON { data["values"].isNull ? data : data["values"] }
    private var keys: [String] {
        values.keys.filter { values[$0].dict.isEmpty && !["min", "max", "ageMs"].contains($0) }
    }

    var body: some View {
        ThemedList {
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.pink) }
            Section {
                HStack {
                    Text("Signal").frame(maxWidth: .infinity, alignment: .leading)
                    col("Now"); col("Min"); col("Max"); col("Age")
                }
                .font(.caption2.bold()).tracking(1).foregroundStyle(.secondary)
                ForEach(keys, id: \.self) { k in
                    HStack {
                        Text(k).font(.caption.monospaced()).lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        col(values[k].display, Theme.ice)
                        col(data["min"][k].display, Theme.cyan)
                        col(data["max"][k].display, Theme.pink)
                        col(data["ageMs"][k].int.map { $0 >= 1000 ? String(format: "%.0fs", Double($0) / 1000) : "\($0)ms" } ?? "—",
                            .secondary)
                    }
                }
            } footer: {
                Text("Min/max since the board started or since the event log was last cleared.")
            }
        }
        .navigationTitle("Live values")
        .task {
            while !Task.isCancelled {
                do {
                    data = try await engine.get("/api/live")
                    error = nil
                } catch {
                    self.error = error.localizedDescription
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func col(_ s: String, _ c: Color = .secondary) -> some View {
        Text(s).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(c)
            .lineLimit(1).minimumScaleFactor(0.6).frame(width: 56, alignment: .trailing)
    }
}

/// The TT-Engine board's OBD/UDS client: poll stats, single DID reads and a
/// DID range scan (for hunting an oil pressure DID).
struct EngineUdsView: View {
    @EnvironmentObject var engine: EngineLink
    @State private var stats = JSON(nil)
    @State private var did = "0x2004"
    @State private var readResult: String?
    @State private var from = "0x1000"
    @State private var to = "0x10FF"
    @State private var scan = JSON(nil)
    @State private var scanning = false
    @State private var scanStarted = Date()
    @State private var error: String?

    private static func parseHex(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        return Int(t.hasPrefix("0x") ? String(t.dropFirst(2)) : t, radix: 16)
    }
    private var rangeCount: Int? {
        guard let a = Self.parseHex(from), let b = Self.parseHex(to), b >= a else { return nil }
        return b - a + 1
    }

    var body: some View {
        ThemedForm {
            Section {
                Toggle("Poll the ECU", isOn: Binding(
                    get: { stats["enabled"].boolValue },
                    set: { on in Task { _ = try? await engine.call("POST", "/api/uds", body: ["enabled": on]); await load() } }))
                .disabled(!engine.apiReady || !stats["compiled"].boolValue)
                ForEach(stats.keys.filter { $0 != "enabled" && $0 != "rates" }, id: \.self) { k in ValueRow(k, stats[k].display) }
                if let error { Text(error).font(.footnote).foregroundStyle(Theme.pink) }
            } header: { SectionTitle("OBD polling") } footer: {
                Text("Timing (0x2004) and knock retard (0x200A-D) are read from the engine ECU over the OBD port (board channel A). The powertrain tap stays listen-only.")
            }
            if !stats["rates"].dict.isEmpty {
                Section {
                    ForEach([("noApp", "Nothing connected"), ("app", "This app"), ("raceChrono", "RaceChrono"),
                             ("appAndRaceChrono", "Both")], id: \.0) { key, title in
                        let r = stats["rates"][key]
                        ValueRow(title, r["seconds"].intValue == 0 ? "—"
                                 : String(format: "%.1f /s over %d s", r["answersPerS"].doubleValue, r["seconds"].intValue))
                    }
                } header: { SectionTitle("ECU answers by Bluetooth use") } footer: {
                    Text("Since TT-Engine started. About the same in every row means Bluetooth isn't slowing the ECU polling.")
                }
            }
            Section {
                TextField("DID (hex)", text: $did).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.body.monospaced())
                Button("Read") { read() }.disabled(!engine.apiReady || Self.parseHex(did) == nil)
                if let readResult { Text(readResult).font(.caption.monospaced()).textSelection(.enabled) }
            } header: { SectionTitle("Read one DID") }
            Section {
                HStack {
                    TextField("From", text: $from).font(.body.monospaced())
                    Text("–")
                    TextField("To", text: $to).font(.body.monospaced())
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(scanning ? "Scanning…" : "Scan \(rangeCount.map { "\($0) DIDs" } ?? "")") { runScan() }
                    .disabled(!engine.apiReady || scanning || rangeCount == nil || (rangeCount ?? 0) > 1024)
                if scanning, let n = rangeCount {
                    let est = Double(n) / 256 * 20
                    TimelineView(.periodic(from: .now, by: 1)) { tl in
                        ProgressView(value: min(tl.date.timeIntervalSince(scanStarted), est), total: est)
                    }
                }
                if !scan.isNull {
                    ValueRow("Found / timeouts", "\(scan["found"].array.count) / \(scan["timeouts"].display)")
                    ForEach(scan["found"].array.indices, id: \.self) { i in
                        let f = scan["found"][i]
                        VStack(alignment: .leading, spacing: 2) {
                            Text(didText(f["did"])).font(.callout.monospaced().weight(.bold)).foregroundStyle(Theme.cyan)
                            Text(f["data"].stringValue).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            } header: { SectionTitle("DID scan") } footer: {
                Text("Up to 1024 DIDs per scan; about 10–20 s per 256. Use it to look for an oil pressure DID.")
            }
        }
        .navigationTitle("ECU over OBD")
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func didText(_ j: JSON) -> String {
        if let s = j.raw as? String { return s }
        return String(format: "0x%04X", j.intValue)
    }

    private func load() async {
        guard !scanning else { return }  // one request at a time; don't queue behind a scan
        do {
            stats = try await engine.get("/api/uds")
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func read() {
        guard let d = Self.parseHex(did) else { return }
        Task {
            do {
                let r = try await engine.call("POST", "/api/uds/read", query: ["did": String(format: "0x%04X", d)])
                readResult = (r["ok"].boolValue ? "" : "No answer / negative: ") + r["response"].stringValue
            } catch {
                readResult = error.localizedDescription
            }
        }
    }

    private func runScan() {
        guard let a = Self.parseHex(from), let b = Self.parseHex(to), let n = rangeCount else { return }
        scanning = true
        scanStarted = Date()
        scan = JSON(nil)
        Task {
            do {
                scan = try await engine.call("POST", "/api/uds/scan",
                                             query: ["from": String(format: "0x%04X", a), "to": String(format: "0x%04X", b)],
                                             timeout: Double(n) / 256 * 30 + 20)
            } catch {
                self.error = "Scan: \(error.localizedDescription)"
            }
            scanning = false
        }
    }
}
