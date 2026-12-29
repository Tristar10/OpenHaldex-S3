import SwiftUI

/// Mirrors the web UI home page: presets, drivetrain, modes, lock ratio.
/// Landscape shows a "pit board" layout for a phone mount.
struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var api: BLEApi
    @EnvironmentObject var presets: PresetStore
    @EnvironmentObject var engine: EngineLink
    @EnvironmentObject var logger: DriveLogger
    @State private var showDash = false
    @Environment(\.verticalSizeClass) private var vSize
    @State private var rearBias: Double = 50
    @State private var editingBias = false
    @State private var launchDismissed = false

    /// Screenshot aid: `-demoLaunch 1|2|3|4` shows that launch stage.
    static let demoLaunch: Int? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-demoLaunch"), i + 1 < a.count else { return nil }
        return Int(a[i + 1])
    }()
    private var launchState: Int { Self.demoLaunch ?? live?.launchState ?? 0 }

    private var s: JSON { model.status }
    // Prefer the 5 Hz live channel; fall back to the last /api/status.
    private var live: LiveStatus? { api.live }
    private var mode: String { live?.mode ?? s["mode"].stringValue }
    private var effective: String { live?.effectiveMode ?? s["effectiveMode"].stringValue }
    private var lockTarget: Int { live?.lockTarget ?? s["telemetry"]["spec"].intValue }
    private var lockActual: Int { Self.demo ?? live?.lockActual ?? s["telemetry"]["act"].intValue }
    /// Screenshot aid: launch with `-demoLock 65` to draw the drivetrain as if
    /// connected at that lock.
    static let demo: Int? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-demoLock"), i + 1 < a.count else { return nil }
        return Int(a[i + 1])
    }()
    private var connected: Bool { Self.demo != nil || model.haldexLive }
    private var tempProtection: Bool { live?.tempProtection ?? s["telemetry"]["tempProtection"].boolValue }
    private var canOk: Bool {
        live.map { $0.canReady && !$0.busFailure } ?? (s["can"]["ready"].boolValue && !s["can"]["busFailure"].boolValue)
    }
    private var clutchTemp: Int? {
        if let live { return live.clutchTempValid ? live.clutchTempC : nil }
        return s["experimental"]["haldexClutchTempValid"].boolValue ? s["experimental"]["haldexClutchTempC"].intValue : nil
    }
    private var tempText: String { clutchTemp.map { "\($0) °C" } ?? "—" }
    private var captureActive: Bool { live?.captureActive ?? s["canviewCaptureMode"].boolValue }
    private var activePreset: Int? { live?.activePreset ?? presets.active }

    static let lockModes = ["5050": 50, "6040": 40, "7030": 30, "8020": 20, "9010": 10, "FWD": 0]

    var body: some View {
        NavigationStack {
            Group {
                if vSize == .compact { pitBoard } else { portrait }
            }
            .background(ThemeBackground())
            .toolbar(vSize == .compact ? .hidden : .visible, for: .navigationBar)
            .toolbar(launchState != 0 && !launchDismissed ? .hidden : .visible, for: .tabBar)
            .navigationTitle("OpenHaldex")
            .refreshable {
                await model.refreshStatus()
                await presets.load(model)
            }
            .task(id: api.state) {
                if model.connected { await presets.load(model) }
            }
        }
        .overlay {
            if launchState != 0 && !launchDismissed {
                launchOverlay.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: launchState != 0 && !launchDismissed)
        .onChange(of: launchState) { _, s in if s == 0 || s == 1 { launchDismissed = false } }
        .onChange(of: mode) { _, m in
            if !editingBias, let r = Self.lockModes[m] { rearBias = Double(r) }
        }
        .onAppear { if let r = Self.lockModes[mode] { rearBias = Double(r) } }
        // Haptics: a tap when a mode or preset lands, a warning when the
        // Haldex temperature protection kicks in.
        .sensoryFeedback(.selection, trigger: mode)
        .sensoryFeedback(.success, trigger: activePreset) { _, new in new != nil }
        .sensoryFeedback(.warning, trigger: tempProtection) { _, new in new }
    }

    @ViewBuilder private var launchOverlay: some View {
        if let demo = Self.demoLaunch {
            LaunchOverlay(state: demo, ms: demo == 3 ? 4870 : 2410, rpm: demo == 1 ? 4100 : 6200,
                          speed: demo == 2 ? 63 : 0, throttle: 100, brakeBar: demo == 1 ? 62 : 0,
                          lock: demo == 1 ? 94 : 100) { launchDismissed = true }
        } else if let live {
            // TT-Engine reads RPM straight off the powertrain bus; prefer it when fresh.
            LaunchOverlay(state: live.launchState, ms: live.launchMs, rpm: engine.fresh?.rpm ?? live.rpm, speed: live.speedKmh,
                          throttle: live.throttle, brakeBar: live.brakeBar, lock: live.lockActual) {
                launchDismissed = true
            }
        }
    }

    // MARK: Portrait

    private var portrait: some View {
        ScrollView {
            VStack(spacing: 16) {
                statusRow
                trackLink
                PresetBar()
                if engine.state == .ready, let e = engine.status { engineCard(e) }
                drivetrain(carHeight: 470)
                modeStrip
                ratioCard
                haldexCard
                if captureActive {
                    Label("CAN View capture is active — controller held in safe state", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.yellow)
                }
            }
            .padding()
        }
    }

    // MARK: Landscape pit board

    private var pitBoard: some View {
        GeometryReader { geo in
            HStack(spacing: 16) {
                HaldexCar(lockActual: lockActual, steeringDeg: live?.steeringDeg, off: mode == "STOCK",
                          live: connected, split: split, height: geo.size.height - 8)
                VStack(spacing: 12) {
                    LockGauge(actual: lockActual, target: lockTarget, live: connected)
                        .frame(width: min(geo.size.height * 0.62, 230), height: min(geo.size.height * 0.62, 230))
                    HStack(spacing: 18) {
                        bigStat("TARGET", "\(lockTarget)%", Theme.pink)
                        bigStat("CLUTCH", tempText, tempProtection ? Theme.pink : Theme.cyan)
                        bigStat("STEER", live?.steeringDeg.map { String(format: "%+.0f°", $0) } ?? "—", Theme.ice)
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) { statusPills; recButton; dashButton }
                    Text(modeLabel(mode).uppercased())
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                    PresetBar()
                    modeGrid(columns: 3)
                }
                .frame(maxWidth: 330)
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
        }
    }

    private func bigStat(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.monospacedDigit().bold()).foregroundStyle(color)
            Text(label).font(.caption2.bold()).tracking(1).foregroundStyle(.secondary)
        }
    }

    // MARK: Pieces

    private var trackLink: some View {
        NavigationLink { TrackView(session: model.track) } label: {
            HStack {
                Label("Track", systemImage: "flag.checkered").font(.headline)
                Spacer()
                Text("Runs and coaching").font(.caption).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.cardStroke))
        }
        .buttonStyle(.plain)
    }

    /// Connection badge with the status pills beside it.
    private var statusRow: some View {
        HStack(spacing: 6) { ConnectionBadge(); recButton; dashButton; Spacer(minLength: 4); statusPills.fixedSize() }
    }

    private var dashButton: some View {
        Button { showDash = true } label: {
            Image(systemName: "gauge.with.needle")
                .padding(.horizontal, 7).padding(.vertical, 4)
                .foregroundStyle(.secondary)
                .background(Capsule().stroke(Color.white.opacity(0.25)))
        }
        .buttonStyle(.plain)
        .fullScreenCover(isPresented: $showDash) {
            DashboardView()
                .environmentObject(api).environmentObject(engine)
                .environmentObject(model.monitor).environmentObject(logger)
        }
    }

    /// One-tap drive log start/stop; details under More → Drive logger.
    private var recButton: some View {
        Button { logger.recording ? logger.stop() : logger.start() } label: {
            HStack(spacing: 4) {
                Image(systemName: logger.recording ? "stop.circle.fill" : "record.circle")
                if logger.recording { Text("REC").font(.caption2.bold()).tracking(1) }
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .foregroundStyle(logger.recording ? Theme.pink : .secondary)
            .background(Capsule().stroke(logger.recording ? Theme.pink : Color.white.opacity(0.25)))
        }
        .buttonStyle(.plain)
    }

    private var statusPills: some View {
        HStack(spacing: 6) {
            pill("CAN", on: canOk, onColor: .green, offColor: Theme.pink, alwaysShow: true)
            pill("AWD", on: lockActual > 0, onColor: Theme.cyan)
            pill("TEMP", on: tempProtection, onColor: Theme.pink)
        }
    }

    private func pill(_ t: String, on: Bool, onColor: Color, offColor: Color? = nil, alwaysShow: Bool = false) -> some View {
        let color = on ? onColor : (offColor ?? Color.gray)
        let lit = on || offColor != nil
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
                .shadow(color: lit ? color : .clear, radius: 3)
            Text(t).font(.caption2.bold()).tracking(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(color.opacity(lit ? 0.22 : 0.08), in: Capsule())
        .overlay(Capsule().stroke(lit ? color.opacity(0.6) : Theme.cardStroke, lineWidth: 1))
        .foregroundStyle(lit ? .white : .secondary)
    }

    private func drivetrain(carHeight: CGFloat) -> some View {
        HaldexVisual(lockActual: lockActual, lockTarget: lockTarget, steeringDeg: live?.steeringDeg,
                     off: mode == "STOCK", live: connected, split: split,
                     clutchTemp: clutchTemp, tempProtection: tempProtection, carHeight: carHeight)
            .card()
    }

    /// Front/rear split to label on the car, only where it is actually known
    /// (Lock modes have a fixed ratio).
    private var split: (front: Int, rear: Int)? {
        guard let r = Self.lockModes[effective] ?? Self.lockModes[mode] else { return nil }
        return (100 - r, r)
    }

    private var modeStrip: some View { modeGrid(columns: 6) }

    private func modeGrid(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            modeButton("Lock", "lock.fill", active: Self.lockModes[mode] != nil) { model.setMode(lockMode(for: rearBias)) }
            modeButton("Throttle", "gauge.open.with.lines.needle.33percent", active: mode == "THROTTLE") { model.setMode("THROTTLE") }
            modeButton("Speed", "speedometer", active: mode == "SPEED") { model.setMode("SPEED") }
            modeButton("RPM", "gauge.with.dots.needle.67percent", active: mode == "RPM") { model.setMode("RPM") }
            modeButton("Map", "square.grid.3x3.fill", active: mode == "MAP") { model.setMode("MAP") }
            modeButton("Off", "power", active: mode == "STOCK") { model.setMode("STOCK") }
        }
    }

    private func modeButton(_ title: String, _ icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                Text(title).font(.caption2.bold())
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                RoundedRectangle(cornerRadius: 12)
                    .fill(active ? AnyShapeStyle(Theme.activeGradient) : AnyShapeStyle(Theme.idle))
                    .shadow(color: active ? Theme.blue.opacity(0.6) : .clear, radius: 8, y: 2)
            }
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? Theme.cyan.opacity(0.7) : Theme.cardStroke, lineWidth: 1))
            .foregroundStyle(active ? .white : Theme.ice.opacity(0.75))
        }
        .buttonStyle(.plain)
    }

    private var ratioCard: some View {
        let rear = Self.lockModes[effective].map(Double.init) ?? rearBias
        return VStack(spacing: 10) {
            if Self.lockModes[mode] == nil {
                // Only Lock has a fixed ratio; Off and the curve/map modes would
                // make a ratio + slider misleading. Tap Lock to get the slider.
                Text(mode == "STOCK" ? "OFF" : modeLabel(mode).uppercased())
                    .font(.system(size: 40, weight: .heavy, design: .rounded))
                Text(modeCaption).font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    ratioNumber(Int(100 - rear), "FRONT")
                    Text(":").font(.largeTitle.bold()).foregroundStyle(.secondary)
                    ratioNumber(Int(rear), "REAR")
                }
                Slider(value: $rearBias, in: 0...50, step: 10) { editing in
                    editingBias = editing
                    if !editing { model.setMode(lockMode(for: rearBias)) }
                }
                Text("Slide to set the Lock ratio (applies Lock mode)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if effective != mode && !effective.isEmpty {
                Text("Effective mode: \(modeLabel(effective)) (trigger/protection override)")
                    .font(.caption).foregroundStyle(Theme.pink)
            }
        }
        .card()
    }

    private var modeCaption: String {
        switch mode {
        case "STOCK": return "Stock Haldex control"
        case "MAP": return "Lock follows the throttle × speed map"
        case "SPEED", "THROTTLE", "RPM": return "Lock follows the \(modeLabel(mode).lowercased()) curve"
        default: return ""
        }
    }

    private func engineCard(_ e: EngineStatus) -> some View {
        NavigationLink { EngineView() } label: {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("Engine")
                EngineCard(status: e)
            }
            .card()
        }
        .buttonStyle(.plain)
    }

    private var haldexCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Haldex")
            ValueRow("Mode", modeLabel(mode))
            ValueRow("Setting", settingText)
            ValueRow("Lock target", "\(lockTarget)%")
            ValueRow("Lock actual", "\(lockActual)%")
            ValueRow("Haldex temp", tempText)
            ValueRow("Coupling open", (live?.couplingOpen ?? s["telemetry"]["couplingOpen"].boolValue) ? "yes" : "no")
        }
        .card()
    }

    private var settingText: String {
        if let r = Self.lockModes[mode] { return "\(100 - r) / \(r)" }
        return modeLabel(mode)
    }

    private func lockMode(for rear: Double) -> String {
        let r = Int(rear)
        if r >= 50 { return "5050" }
        if r >= 40 { return "6040" }
        if r >= 30 { return "7030" }
        if r >= 20 { return "8020" }
        if r >= 10 { return "9010" }
        return "FWD"
    }

    private func ratioNumber(_ v: Int, _ label: String) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: String(v)).font(.system(size: 52, weight: .heavy, design: .rounded).monospacedDigit())
            Text(label).font(.caption.bold()).tracking(1.5).foregroundStyle(.secondary)
        }
    }
}

extension View {
    func card() -> some View {
        padding()
            .frame(maxWidth: .infinity)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.cardStroke, lineWidth: 1))
    }
}
