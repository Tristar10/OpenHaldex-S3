import AVKit
import SwiftUI

/// A run's video with the overlay, and a button for each corner. If another run was faster
/// in that corner and has a video, it plays underneath from the same spot on the course.
struct RunVideo: View {
    struct Other: Equatable { var url: URL, at: Double, name: String }

    @ObservedObject var session: TrackSession
    let run: SavedRun
    let name: String
    let url: URL
    @State private var player: AVPlayer?
    @State private var second: AVPlayer?
    @State private var other: Other?
    @State private var data: OverlayData?
    @State private var sharing = false
    @AppStorage(OverlayPrefs.show) private var overlay = true
    // The shift is part of `start`.
    @AppStorage(OverlayPrefs.shift) private var shift = 0.0

    /// Where the run starts in the clip, in seconds.
    private var start: Double { session.video(run)?.start ?? 0 }
    private var report: CoachReport? { session.selected == run.id ? session.report : nil }

    var body: some View {
        VStack(spacing: 10) {
            screen(player, overlay ? data : nil)
            if let other {
                Text(other.name).font(.caption).foregroundStyle(.secondary)
                screen(second, nil)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("Start") { show(nil) }.tint(.gray)
                    ForEach(report?.sections ?? []) { s in
                        if s.at != nil { Button("\(s.n)") { show(s) }.tint(CourseMap.color(s)).accessibilityLabel("Corner \(s.n)") }
                    }
                }
                .buttonStyle(.bordered).monospacedDigit()
            }
            HStack {
                Menu { options } label: { Label("Overlay", systemImage: "gauge.with.needle") }.menuActionDismissBehavior(.disabled)
                Spacer()
                Button { player?.pause(); second?.pause(); sharing = true } label: { Label("Share video", systemImage: "square.and.arrow.up") }
                    .disabled(data == nil)
            }
            .buttonStyle(.borderless).font(.callout)
        }
        .task(id: "\(run.id) \(report?.delta?.run ?? "") \(report?.delta?.d.last ?? 0) \(session.ideal?.time ?? 0)") {
            let ideal = session.ideal, run = run, delta = report?.delta
            let rival = session.runs.firstIndex { $0.id == delta?.run }.map { "run \($0 + 1)" } ?? "best"
            data = await Task.detached { OverlayData(run, delta: delta, rival: rival, ideal: ideal) }.value
        }
        .sheet(isPresented: $sharing) {
            if let data { OverlayExportView(session: session, run: run, data: data, name: name + String(format: " %.3f", run.time)) }
        }
        .task(id: url) {
            other = nil
            second = nil
            player = make(url)
            await seek(player, start - 1)
        }
        .onDisappear { player?.pause(); second?.pause() }
        // Watching is looking at the phone: the page stays on.
        .task {
            while !Task.isCancelled {
                if player?.rate ?? 0 > 0 { session.touched() }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    @ViewBuilder private var options: some View {
        Toggle("Show the overlay", isOn: $overlay)
        Section {
            Button("Move it 0.1 s earlier") { shift = ((shift + 0.1) * 10).rounded() / 10 }
            Button("Move it 0.1 s later") { shift = ((shift - 0.1) * 10).rounded() / 10 }
        } header: { Text(shift == 0 ? "If it doesn't match the video" : String(format: "Moved by %.1f s, for all runs", abs(shift))) }
    }

    /// The other run's video, if that was the best go at this corner.
    private func best(_ s: CoachReport.Section) -> Other? {
        guard s.bestRun != run.id, let at = s.bestAt, let i = session.runs.firstIndex(where: { $0.id == s.bestRun }),
              let b = session.video(session.runs[i]) else { return nil }
        return .init(url: b.url, at: b.start + at, name: "Run \(i + 1), your best here")
    }

    private func screen(_ p: AVPlayer?, _ data: OverlayData?) -> some View {
        VideoPlayer(player: p) {
            if let p, let data { OverlayView(data: data) { [start] in p.currentTime().seconds - start } }
        }
        .aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
    }
    private func make(_ u: URL) -> AVPlayer {
        let p = AVPlayer(url: u)
        p.isMuted = true
        return p
    }
    private func seek(_ p: AVPlayer?, _ t: Double) async {
        _ = await p?.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// A second early, to see the way in. Both start together once both are in place.
    private func show(_ s: CoachReport.Section?) {
        player?.pause()
        second?.pause()
        let new = s.flatMap { best($0) }
        if new?.url != other?.url { second = new.map { make($0.url) } }
        other = new
        let a = player, b = second
        Task {
            await seek(a, start + (s?.at ?? 0) - 1)
            if let new { await seek(b, new.at - 1) }
            a?.play()
            b?.play()
        }
    }
}
