import SwiftUI

/// Full-screen gauge dashboard for a phone mount. Best in landscape; four big
/// dials (choosable) plus a strip of smaller readouts. Keeps the screen on.
struct DashboardView: View {
    @EnvironmentObject var api: BLEApi
    @EnvironmentObject var engine: EngineLink
    @EnvironmentObject var monitor: SessionMonitor
    @EnvironmentObject var logger: DriveLogger
    @Environment(\.dismiss) private var dismiss
    @AppStorage("dash.gauges") private var gaugeList = "rpm,boost,speed,lock"
    @State private var picking = false

    enum Gauge: String, CaseIterable, Identifiable {
        case rpm, boost, speed, lock, torque, hp, throttle, coolant, oil, intake, timing, knock, brake, clutch
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rpm: "RPM"
            case .boost: "BOOST BAR"
            case .speed: "KM/H"
            case .lock: "HALDEX %"
            case .torque: "TORQUE NM"
            case .hp: "EST HP"
            case .throttle: "THROTTLE %"
            case .coolant: "COOLANT °C"
            case .oil: "OIL °C"
            case .intake: "INTAKE °C"
            case .timing: "TIMING °"
            case .knock: "KNOCK °"
            case .brake: "BRAKE BAR"
            case .clutch: "CLUTCH °C"
            }
        }
        var range: ClosedRange<Double> {
            switch self {
            case .rpm: 0...7500
            case .boost: -1...2.5
            case .speed: 0...260
            case .lock, .throttle: 0...100
            case .torque: 0...500
            case .hp: 0...400
            case .coolant: 40...130
            case .oil: 40...150
            case .intake: 0...80
            case .timing: -10...40
            case .knock: -10...0
            case .brake: 0...150
            case .clutch: 0...150
            }
        }
        /// Fraction of the range from which the arc turns pink.
        var redFrom: Double? {
            switch self {
            case .rpm: 0.86
            case .coolant: 0.78
            case .oil: 0.82
            case .intake: 0.75
            default: nil
            }
        }
        var decimals: Int { self == .boost ? 2 : (self == .timing || self == .knock ? 1 : 0) }
    }

    private var gauges: [Gauge] {
        let g = gaugeList.split(separator: ",").compactMap { Gauge(rawValue: String($0)) }
        return g.isEmpty ? [.rpm, .boost, .speed, .lock] : g
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Theme.navy.ignoresSafeArea()
                VStack(spacing: 10) {
                    controls
                    if !monitor.activeAlerts.isEmpty {
                        Text(monitor.activeAlerts.joined(separator: " · "))
                            .font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 6)
                            .background(Theme.pink, in: Capsule())
                    }
                    Spacer(minLength: 0)
                    let cols = landscape ? min(gauges.count, 4) : 2
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                        ForEach(gauges) { g in
                            Dial(gauge: g, value: value(g))
                                .frame(height: landscape ? geo.size.height * 0.58 : geo.size.width * 0.46)
                        }
                    }
                    Spacer(minLength: 0)
                    strip
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
        .statusBarHidden()
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { if !logger.recording { UIApplication.shared.isIdleTimerDisabled = false } }
        .sheet(isPresented: $picking) { picker }
    }

    private var controls: some View {
                HStack(spacing: 14) {
                    Spacer()
                    Button { logger.recording ? logger.stop() : logger.start() } label: {
                        Image(systemName: logger.recording ? "stop.circle.fill" : "record.circle")
                            .foregroundStyle(logger.recording ? Theme.pink : .secondary)
                    }
                    Button { picking = true } label: { Image(systemName: "slider.horizontal.3") }
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                }
                .font(.title2).foregroundStyle(.secondary)
    }

    private var strip: some View {
        let e = engine.fresh
        let l = api.live
        return HStack {
            tile(e?.gearText ?? "—", "GEAR", Theme.cyan)
            tile(e?.torqueNm.map(String.init) ?? "—", "NM", Theme.pink)
            tile(e?.estHp.map(String.init) ?? "—", "HP", Theme.pink)
            tile(e?.coolantC.map { "\($0)°" } ?? "—", "COOL", Theme.ice)
            tile(e?.oilC.map { "\($0)°" } ?? "—", "OIL", Theme.ice)
            tile(e?.worstKnockDeg.map { String(format: "%.1f", $0) } ?? "—", "KNOCK",
                 (e?.worstKnockDeg ?? 0) < 0 ? .orange : Theme.ice)
            tile(l.map { $0.mode } ?? "—", "MODE", Theme.cyan)
            tile(monitor.peaks[.hp].map { String(format: "%.0f", $0.value) } ?? "—", "PEAK HP", .secondary)
        }
    }

    private func tile(_ v: String, _ l: String, _ c: Color) -> some View {
        VStack(spacing: 1) {
            Text(v).font(.system(.title3, design: .rounded).weight(.heavy).monospacedDigit()).foregroundStyle(c)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(l).font(.caption2.bold()).tracking(0.5).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    private func value(_ g: Gauge) -> Double? {
        let e = engine.fresh
        let l = api.live
        switch g {
        case .rpm: return (e?.rpm ?? l?.rpm).map(Double.init)
        case .boost: return e?.boostMbar.map { Double($0) / 1000 }
        case .speed: return l.map { Double($0.speedKmh) }
        case .lock: return l.map { Double($0.lockActual) }
        case .torque: return e?.torqueNm.map(Double.init)
        case .hp: return e?.estHp.map(Double.init)
        case .throttle: return e?.pedalPct ?? l.map { Double($0.throttle) }
        case .coolant: return e?.coolantC.map(Double.init)
        case .oil: return e?.oilC.map(Double.init)
        case .intake: return e?.intakeC.map(Double.init)
        case .timing: return e?.timingDeg
        case .knock: return e?.worstKnockDeg
        case .brake: return l.map(\.brakeBar)
        case .clutch: return l.flatMap { $0.clutchTempValid ? Double($0.clutchTempC) : nil }
        }
    }

    private var picker: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Gauge.allCases) { g in
                        Button {
                            var list = gauges
                            if let i = list.firstIndex(of: g) { if list.count > 1 { list.remove(at: i) } }
                            else if list.count < 4 { list.append(g) }
                            gaugeList = list.map(\.rawValue).joined(separator: ",")
                        } label: {
                            HStack {
                                Text(g.title).foregroundStyle(.primary)
                                Spacer()
                                if let i = gauges.firstIndex(of: g) {
                                    Text("\(i + 1)").foregroundStyle(Theme.cyan)
                                }
                            }
                        }
                    }
                } footer: { Text("Pick up to four dials; they show in the order chosen.") }
            }
            .navigationTitle("Dials")
            .toolbar { Button("Done") { picking = false } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 270° arc gauge with a needle and a big centre readout.
struct Dial: View {
    let gauge: DashboardView.Gauge
    let value: Double?

    private var fraction: Double {
        guard let value else { return 0 }
        let r = gauge.range
        return min(max((value - r.lowerBound) / (r.upperBound - r.lowerBound), 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let line = size * 0.07
            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(135))
                if let red = gauge.redFrom {
                    Circle().trim(from: 0.75 * red, to: 0.75)
                        .stroke(Theme.pink.opacity(0.35), style: StrokeStyle(lineWidth: line, lineCap: .butt))
                        .rotationEffect(.degrees(135))
                }
                Circle().trim(from: 0, to: 0.75 * fraction)
                    .stroke(arcColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(135))
                    .animation(.linear(duration: 0.1), value: fraction)
                VStack(spacing: 0) {
                    Text(text)
                        .font(.system(size: size * 0.24, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(value == nil ? .secondary : Theme.ice)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(gauge.title).font(.system(size: max(10, size * 0.07), weight: .bold)).tracking(1)
                        .foregroundStyle(.secondary)
                }
                .padding(line * 1.6)
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var text: String {
        guard let value else { return "—" }
        return String(format: "%.\(gauge.decimals)f", value)
    }

    private var arcColor: Color {
        if let red = gauge.redFrom, fraction >= red { return Theme.pink }
        return Theme.cyan
    }
}
