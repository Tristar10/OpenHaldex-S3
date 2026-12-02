import Charts
import SwiftUI

/// Opens a drive_*.csv from the logger: pick channels, scrub one shared time
/// axis across stacked charts, and see min/max/avg per channel.
struct LogViewerView: View {
    let url: URL
    @State private var log: ParsedLog?
    @State private var error: String?
    @State private var selected: [String] = ["oh_rpm", "eng_rpm", "boost_mbar", "lock_actual", "speed_kmh"]
    @State private var cursor: Double?
    @State private var picking = false

    var body: some View {
        ScrollView {
            if let error {
                Text(error).foregroundStyle(Theme.pink).padding()
            } else if let log {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(String(format: "%@ · %.0f s · %d rows", log.startText, log.duration, log.rowCount))
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button { picking = true } label: { Label("Channels", systemImage: "slider.horizontal.3") }
                            .font(.footnote)
                    }
                    if let cursor {
                        Text(String(format: "t = %.2f s", cursor)).font(.caption.monospacedDigit()).foregroundStyle(Theme.cyan)
                    }
                    ForEach(selected.filter { log.series[$0] != nil }, id: \.self) { key in
                        channelChart(key, log)
                    }
                    if selected.allSatisfy({ log.series[$0] == nil }) {
                        Text("None of the chosen channels has data in this log. Tap Channels.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding()
            } else {
                ProgressView().padding(40)
            }
        }
        .background(ThemeBackground())
        .navigationTitle(url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "drive_", with: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: url) }
        .task {
            let u = url
            let result = await Task.detached { Result { try ParsedLog(url: u) } }.value
            switch result {
            case .success(let l): log = l
            case .failure(let e): error = e.localizedDescription
            }
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                List(log?.numericColumns ?? [], id: \.self) { key in
                    Button {
                        if let i = selected.firstIndex(of: key) { selected.remove(at: i) } else { selected.append(key) }
                    } label: {
                        HStack {
                            Text(ParsedLog.label(key)).foregroundStyle(.primary)
                            Spacer()
                            if selected.contains(key) { Image(systemName: "checkmark").foregroundStyle(Theme.cyan) }
                        }
                    }
                }
                .navigationTitle("Channels")
                .toolbar { Button("Done") { picking = false } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func channelChart(_ key: String, _ log: ParsedLog) -> some View {
        let pts = log.series[key] ?? []
        let stats = log.stats[key]
        let at = cursor.flatMap { c in pts.min(by: { abs($0.t - c) < abs($1.t - c) }) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(ParsedLog.label(key)).font(.caption.bold()).tracking(0.5)
                Spacer()
                if let at {
                    Text(fmt(at.v)).font(.callout.monospacedDigit().bold()).foregroundStyle(Theme.cyan)
                }
            }
            Chart {
                ForEach(pts) { p in
                    LineMark(x: .value("t", p.t), y: .value(key, p.v))
                        .foregroundStyle(Theme.cyan)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                if let cursor {
                    RuleMark(x: .value("t", cursor)).foregroundStyle(Theme.pink.opacity(0.7))
                }
            }
            .chartXSelection(value: $cursor)
            .chartXScale(domain: 0...max(log.duration, 1))
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
            .frame(height: 110)
            if let stats {
                Text("min \(fmt(stats.min))   max \(fmt(stats.max))   avg \(fmt(stats.avg))")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func fmt(_ v: Double) -> String {
        abs(v) >= 100 || v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }
}

struct ParsedLog: Sendable {
    struct Point: Identifiable, Sendable {
        let t: Double
        let v: Double
        var id: Double { t }
    }
    struct Stats: Sendable { let min: Double; let max: Double; let avg: Double }

    let series: [String: [Point]]
    let stats: [String: Stats]
    let numericColumns: [String]
    let duration: Double
    let rowCount: Int
    let startText: String

    static let labels: [String: String] = [
        "lock_target": "Haldex lock target %", "lock_actual": "Haldex lock actual %", "speed_kmh": "Speed km/h",
        "throttle_pct": "Throttle % (OpenHaldex)", "oh_rpm": "RPM (OpenHaldex)", "brake_bar": "Brake bar",
        "steering_deg": "Steering °", "clutch_temp_c": "Clutch temp °C", "reverse": "Reverse",
        "launch_state": "Launch state", "launch_ms": "Launch ms", "preset": "Preset",
        "eng_rpm": "RPM (TT-Engine)", "torque_nm": "Torque Nm", "torque_req_nm": "Requested torque Nm",
        "est_hp": "Est. hp", "boost_mbar": "Boost mbar", "map_rel_mbar": "Relative MAP mbar",
        "pedal_pct": "Pedal %", "selector": "Selector", "coolant_c": "Coolant °C", "oil_c": "Oil °C",
        "intake_c": "Intake °C", "timing_deg": "Timing °", "knock1_deg": "Knock cyl 1 °",
        "knock2_deg": "Knock cyl 2 °", "knock3_deg": "Knock cyl 3 °", "knock4_deg": "Knock cyl 4 °",
        "eng_fresh": "Engine data fresh",
    ]
    static func label(_ k: String) -> String { labels[k] ?? k }

    init(url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        var lines = text.split(whereSeparator: \.isNewline)
        guard !lines.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let header = lines.removeFirst().split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let tIdx = header.firstIndex(of: "t_s") else { throw CocoaError(.fileReadCorruptFile) }
        let timeIdx = header.firstIndex(of: "time")
        rowCount = lines.count
        startText = {
            guard let timeIdx, let first = lines.first else { return "" }
            let c = first.split(separator: ",", omittingEmptySubsequences: false)
            guard c.count > timeIdx, let d = ISO8601DateFormatter.withFraction.date(from: String(c[timeIdx])) else { return "" }
            return d.formatted(date: .abbreviated, time: .shortened)
        }()

        // Keep at most ~1500 points per channel (stride over rows).
        let stride = max(1, lines.count / 1500)
        var raw = [[Point]](repeating: [], count: header.count)
        var mins = [Double](repeating: .infinity, count: header.count)
        var maxs = [Double](repeating: -.infinity, count: header.count)
        var sums = [Double](repeating: 0, count: header.count)
        var counts = [Int](repeating: 0, count: header.count)
        var lastT = 0.0
        for (n, line) in lines.enumerated() {
            let c = line.split(separator: ",", omittingEmptySubsequences: false)
            guard c.count > tIdx, let t = Double(c[tIdx]) else { continue }
            lastT = t
            for i in 0..<min(c.count, header.count) where i != tIdx {
                guard let v = Double(c[i]) else { continue }
                mins[i] = Swift.min(mins[i], v); maxs[i] = Swift.max(maxs[i], v)
                sums[i] += v; counts[i] += 1
                if n % stride == 0 { raw[i].append(Point(t: t, v: v)) }
            }
        }
        duration = lastT
        var s: [String: [Point]] = [:]
        var st: [String: Stats] = [:]
        var cols: [String] = []
        for (i, name) in header.enumerated() where i != tIdx && counts[i] > 0 {
            s[name] = raw[i]
            st[name] = Stats(min: mins[i], max: maxs[i], avg: sums[i] / Double(counts[i]))
            cols.append(name)
        }
        series = s
        stats = st
        numericColumns = cols
    }
}

extension ISO8601DateFormatter {
    static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
