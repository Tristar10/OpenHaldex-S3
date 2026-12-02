import Combine
import Foundation
import SwiftUI

/// Records the OpenHaldex live channel (5 Hz) and the TT-Engine live packet
/// (10 Hz) into one CSV per session, in Documents/Logs (visible in the Files
/// app). A row is written on every update from either board, carrying the
/// latest values of both, so the file runs at roughly 15 rows/s. Driven by the
/// BLE notifications themselves, so it keeps going with the screen locked.
@MainActor
final class DriveLogger: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var rows = 0
    @Published private(set) var startedAt: Date?
    @Published private(set) var files: [URL] = []

    private weak var api: BLEApi?
    private weak var engine: EngineLink?
    private var handle: FileHandle?
    private var currentURL: URL?
    private var subs = Set<AnyCancellable>()
    private var buffer = ""
    private var lastFlush = Date()
    private var t0 = Date()

    static let header = [
        "t_s", "time",
        // OpenHaldex
        "mode", "effective_mode", "lock_target", "lock_actual", "speed_kmh", "throttle_pct", "oh_rpm",
        "brake_bar", "steering_deg", "clutch_temp_c", "reverse", "launch_state", "launch_ms", "preset",
        // TT-Engine
        "eng_rpm", "torque_nm", "torque_req_nm", "est_hp", "boost_mbar", "map_rel_mbar", "pedal_pct",
        "gear", "selector", "coolant_c", "oil_c", "intake_c", "timing_deg",
        "knock1_deg", "knock2_deg", "knock3_deg", "knock4_deg", "eng_fresh",
    ].joined(separator: ",")

    static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func attach(api: BLEApi, engine: EngineLink) {
        self.api = api
        self.engine = engine
        refreshFiles()
    }

    func start() {
        guard !recording, let api, let engine else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = Self.folder.appendingPathComponent("drive_\(f.string(from: Date())).csv")
        FileManager.default.createFile(atPath: url.path, contents: Data((Self.header + "\n").utf8))
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile()
        handle = h
        currentURL = url
        t0 = Date()
        startedAt = t0
        rows = 0
        buffer = ""
        recording = true
        UIApplication.shared.isIdleTimerDisabled = true

        api.$live.map { _ in () }
            .merge(with: engine.$status.map { _ in () })
            .sink { [weak self] in self?.writeRow() }
            .store(in: &subs)
        refreshFiles()
    }

    func stop() {
        guard recording else { return }
        subs.removeAll()
        flush()
        try? handle?.close()
        handle = nil
        recording = false
        startedAt = nil
        UIApplication.shared.isIdleTimerDisabled = false
        refreshFiles()
    }

    func delete(_ url: URL) {
        if url == currentURL && recording { return }
        try? FileManager.default.removeItem(at: url)
        refreshFiles()
    }

    func refreshFiles() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        files = urls.filter { $0.pathExtension == "csv" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private func writeRow() {
        guard recording else { return }
        let now = Date()
        let l = api?.live
        let e = engine?.status
        func o<T>(_ v: T?) -> String { v.map { "\($0)" } ?? "" }
        func d(_ v: Double?, _ p: Int = 1) -> String { v.map { String(format: "%.\(p)f", $0) } ?? "" }
        let fresh = e?.powertrainFresh == true
        let eng: [String] = fresh ? [
            o(e?.rpm), o(e?.torqueNm), o(e?.torqueReqNm), o(e?.estHp), o(e?.boostMbar), o(e?.mapRelMbar),
            d(e?.pedalPct), e?.gearText ?? "", o(e?.selector), o(e?.coolantC), o(e?.oilC), o(e?.intakeC),
            d(e?.timingDeg, 2), d(e?.knockDeg[0]), d(e?.knockDeg[1]), d(e?.knockDeg[2]), d(e?.knockDeg[3]), "1",
        ] : Array(repeating: "", count: 17) + [e == nil ? "" : "0"]
        let oh: [String] = l.map { l in [
            l.mode, l.effectiveMode, "\(l.lockTarget)", "\(l.lockActual)", "\(l.speedKmh)", "\(l.throttle)",
            "\(l.rpm)", String(format: "%.1f", l.brakeBar), d(l.steeringDeg), l.clutchTempValid ? "\(l.clutchTempC)" : "",
            l.reverse ? "1" : "0", "\(l.launchState)", "\(l.launchMs)", o(l.activePreset),
        ] } ?? Array(repeating: "", count: 14)
        let cols = [String(format: "%.3f", now.timeIntervalSince(t0)), Self.iso.string(from: now)] + oh + eng
        buffer += cols.joined(separator: ",") + "\n"
        rows += 1
        if now.timeIntervalSince(lastFlush) > 1 { flush() }
    }

    private func flush() {
        guard !buffer.isEmpty, let handle else { return }
        handle.write(Data(buffer.utf8))
        buffer = ""
        lastFlush = Date()
    }
}

struct LoggerView: View {
    @EnvironmentObject var logger: DriveLogger
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var engine: EngineLink

    var body: some View {
        ThemedList {
            Section {
                HStack {
                    Circle().fill(logger.recording ? Theme.pink : Color.white.opacity(0.2)).frame(width: 10, height: 10)
                    Text(logger.recording ? "Recording" : "Stopped").font(.headline)
                    Spacer()
                    if let s = logger.startedAt {
                        TimelineView(.periodic(from: s, by: 1)) { ctx in
                            Text(elapsed(ctx.date.timeIntervalSince(s))).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                if logger.recording { ValueRow("Rows", "\(logger.rows)") }
                ValueRow("OpenHaldex", model.api.live != nil ? "live" : "not connected")
                ValueRow("TT-Engine", engine.status?.powertrainFresh == true ? "live" : (engine.state == .ready ? "connected, no engine data" : "not connected"))
                Button(logger.recording ? "Stop recording" : "Start recording") {
                    logger.recording ? logger.stop() : logger.start()
                }
                .foregroundStyle(logger.recording ? Theme.pink : Theme.cyan)
            } footer: {
                Text("Writes one CSV per session: Haldex mode and lock, speed, throttle, brake, steering, plus the TT-Engine values (rpm, torque, est. hp, boost, temps, gear, timing, knock). About 15 rows a second. Keeps recording with the screen locked; the screen stays on while this is running. Files are also in the Files app → On My iPhone → OpenHaldex → Logs.")
            }
            ThemedSection("Saved logs") {
                if logger.files.isEmpty {
                    Text("No logs yet.").foregroundStyle(.secondary)
                }
                ForEach(logger.files, id: \.self) { url in
                    HStack {
                        NavigationLink { LogViewerView(url: url) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(url.deletingPathExtension().lastPathComponent).font(.callout.monospacedDigit())
                                Text(size(url)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                            .buttonStyle(.borderless)
                    }
                    .swipeActions {
                        Button(role: .destructive) { logger.delete(url) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
        }
        .navigationTitle("Logger")
        .onAppear { logger.refreshFiles() }
    }

    private func elapsed(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    private func size(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
