import AVKit
import SwiftUI

/// Tries the Dragy and the Osmo one at a time, standing still.
@MainActor
final class ConnectionTest: ObservableObject {
    enum Step: Equatable { case waiting, running(String), ok(String), failed(String) }

    @Published private(set) var testingGPS = false
    @Published private(set) var testingCamera = false
    @Published private(set) var connect = Step.waiting
    @Published private(set) var record = Step.waiting
    @Published private(set) var download = Step.waiting
    @Published private(set) var clip: URL?

    private let gps: GpsLink, camera: OsmoLink, clips: ClipFetcher
    private var task: Task<Void, Never>?

    init(session: TrackSession) {
        gps = session.gps
        camera = session.camera
        clips = session.clips
    }

    func toggleGPS() {
        testingGPS.toggle()
        LinkLog.shared.add("test", testingGPS ? "Dragy test on" : "Dragy test off")
        testingGPS ? gps.start() : gps.stop()
    }

    func startCamera() {
        guard !testingCamera, !clips.busy else { return }
        testingCamera = true
        connect = .running("Searching. Is the Osmo on?")
        record = .waiting
        download = .waiting
        clip = nil
        LinkLog.shared.add("test", "Osmo test started")
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in await self?.cameraSteps() }
    }

    /// Also when the page is left.
    func stop() {
        if testingGPS { toggleGPS() }
        guard testingCamera else { return }
        if clips.busy { clips.cancel() }
        task?.cancel()
    }

    private func cameraSteps() async {
        await runSteps()
        if camera.recording { camera.record(false); try? await Task.detached { try await Task.sleep(nanoseconds: 1_500_000_000) }.value }
        camera.stop()
        func ended(_ s: Step) -> Step { if case .running = s { return .failed("Stopped.") } else { return s } }
        connect = ended(connect)
        record = ended(record)
        download = ended(download)
        LinkLog.shared.add("test", "connect \(connect), record \(record), download \(download)")
        LinkLog.shared.add("test", "Osmo test ended")
        UIApplication.shared.isIdleTimerDisabled = false
        testingCamera = false
    }

    /// Looks every 0.1 s until true. False when time is up or the test was stopped.
    private func wait(_ seconds: Double, for done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Task.isCancelled || Date() > end { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !Task.isCancelled
    }

    private func runSteps() async {
        camera.start()
        let connected = await wait(60) {
            if camera.state == .approve, connect != .running("Accept the phone on the camera's screen.") {
                connect = .running("Accept the phone on the camera's screen.")
            }
            return camera.state == .ready || camera.state == .rejected
        }
        guard connected, camera.state == .ready else {
            if !Task.isCancelled {
                connect = .failed(camera.state == .off ? "Bluetooth is off or not allowed for OpenHaldex."
                                  : camera.problem ?? "No answer from the camera within a minute.")
            }
            return
        }
        connect = .ok(camera.name)

        record = .running("Starting")
        camera.record(true)
        let started = Date().timeIntervalSince1970
        guard await wait(7, for: { camera.recording || camera.problem != nil }), camera.recording else {
            if !Task.isCancelled { record = .failed(camera.problem ?? "The camera didn't start recording.") }
            return
        }
        record = .running("Recording 6 seconds. Does the camera show it?")
        _ = await wait(6) { false }
        guard !Task.isCancelled else { return }
        camera.record(false)
        let seconds = Date().timeIntervalSince1970 - started
        guard await wait(7, for: { !camera.recording || camera.problem != nil }), !camera.recording else {
            if !Task.isCancelled { record = .failed(camera.problem ?? "The camera didn't stop recording.") }
            return
        }
        record = .ok("Started and stopped")

        download = .running("Closing the clip")
        _ = await wait(3) { false }
        guard !Task.isCancelled else { return }
        camera.stop()
        download = .running("See below")
        var finished = false
        clips.start([.init(run: "test", started: started, seconds: seconds, newest: true)], taken: [], joinWithin: 300) { [weak self] _, name, file in
            let to = FileManager.default.temporaryDirectory.appendingPathComponent("osmo-test.mp4")
            try? FileManager.default.removeItem(at: to)
            guard (try? FileManager.default.moveItem(at: file, to: to)) != nil else { return }
            LinkLog.shared.add("test", "saved \(name)")
            self?.clip = to
        } done: { finished = true }
        // Runs until the download itself ends, also after a cancel, so the camera is handed back.
        while !finished { try? await Task.detached { try await Task.sleep(nanoseconds: 200_000_000) }.value }
        if clip != nil { download = .ok("Clip on the phone") }
        else if case .failed(let why) = clips.phase { download = .failed(why) }
    }
}

struct ConnectionTestView: View {
    @StateObject private var test: ConnectionTest
    @ObservedObject private var gps: GpsLink
    @ObservedObject private var clips: ClipFetcher
    @State private var log: URL?
    @State private var player: AVPlayer?

    init(session: TrackSession) {
        _test = StateObject(wrappedValue: ConnectionTest(session: session))
        gps = session.gps
        clips = session.clips
    }

    var body: some View {
        ThemedList {
            Section {
                Button(test.testingGPS ? "Stop" : "Test the Dragy") { test.toggleGPS() }.font(.headline)
                if test.testingGPS {
                    row("Connected", gps.state == .ready ? .ok(gps.name + (gps.battery.map { ", \($0)% battery" } ?? ""))
                        : gps.state == .off ? .failed("Bluetooth is off or not allowed for OpenHaldex.") : .running("Searching. Is the Dragy on?"))
                    row("Sends data", gps.rate > 0 ? .ok("\(gps.rate) times a second") : after(.ready, "Waiting"))
                    row("Knows where it is", position)
                    row("Full speed, 25 Hz", gps.rate >= 22 ? .ok("\(gps.rate) Hz") : gps.problem.map { .failed($0) } ?? after(.ready, "Waiting"))
                }
            } header: {
                SectionTitle("Dragy").textCase(nil)
            } footer: { Text("Do this outside. A cold start can take a minute or two.") }

            Section {
                Button(test.testingCamera ? "Stop" : "Test the Osmo") { test.testingCamera ? test.stop() : test.startCamera() }.font(.headline)
                if test.testingCamera || test.connect != .waiting {
                    row("Connected", test.connect)
                    row("Records", test.record)
                    row("Sends the clip", test.download)
                    ClipProgress(clips: clips)
                    if let player { VideoPlayer(player: player).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10)) }
                }
            } header: {
                SectionTitle("Osmo").textCase(nil)
            } footer: { Text("Switch the camera on in video mode. It records one short clip, and the clip stays on the card.") }

            Section {
                if let log { ShareLink("Share the test log", item: log) }
            } footer: { Text("If something fails, send this log. It has no positions and no Wi-Fi password.") }
        }
        .navigationTitle("Test connections")
        .onChange(of: test.clip) { _, url in
            player = url.map { AVPlayer(url: $0) }
            player?.isMuted = true
            player?.play()
        }
        .task {
            while !Task.isCancelled {
                let u = FileManager.default.temporaryDirectory.appendingPathComponent("connection-test.txt")
                if (try? LinkLog.shared.text.write(to: u, atomically: true, encoding: .utf8)) != nil { log = u }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .onDisappear { player?.pause(); test.stop() }
    }

    private func after(_ s: GpsLink.LinkState, _ text: String) -> ConnectionTest.Step { gps.state == s ? .running(text) : .waiting }

    private var position: ConnectionTest.Step {
        guard let f = gps.shown else { return after(.ready, "Waiting") }
        return f.good ? .ok(String(format: "within %.1f ft, %d satellites", f.hAcc * 3.281, f.sats)) : .running("\(f.sats) satellites so far")
    }

    private func row(_ title: String, _ step: ConnectionTest.Step) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            switch step {
            case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
            case .running: ProgressView().controlSize(.small)
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.cyan)
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.pink)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                switch step {
                case .waiting: EmptyView()
                case .running(let t), .ok(let t), .failed(let t): Text(t).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
