import AVKit
import SwiftUI

/// A run's video, with a button for each corner. If another run was faster in that
/// corner and has a video, it plays underneath from the same spot on the course.
struct RunVideo: View {
    struct Other: Equatable { var url: URL, at: Double, name: String }

    let url: URL
    /// Where the run starts in the clip, in seconds.
    let start: Double
    let sections: [CoachReport.Section]
    /// The video of the best go at a corner.
    let best: (CoachReport.Section) -> Other?
    @State private var player: AVPlayer?
    @State private var second: AVPlayer?
    @State private var other: Other?

    var body: some View {
        VStack(spacing: 10) {
            screen(player)
            if let other {
                Text(other.name).font(.caption).foregroundStyle(.secondary)
                screen(second)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("Start") { show(nil) }.tint(.gray)
                    ForEach(sections) { s in
                        if s.at != nil { Button("\(s.n)") { show(s) }.tint(CourseMap.color(s)).accessibilityLabel("Corner \(s.n)") }
                    }
                }
                .buttonStyle(.bordered).monospacedDigit()
            }
        }
        .task(id: url) {
            other = nil
            second = nil
            player = make(url)
            await seek(player, start - 1)
        }
        .onDisappear { player?.pause(); second?.pause() }
    }

    private func screen(_ p: AVPlayer?) -> some View {
        VideoPlayer(player: p).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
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
        let new = s.flatMap(best)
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
