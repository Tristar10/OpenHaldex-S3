import AVKit
import SwiftUI

/// A run's video, with a button for each corner.
struct RunVideo: View {
    let url: URL
    /// Where the run starts in the clip, in seconds.
    let start: Double
    let sections: [CoachReport.Section]
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 10) {
            VideoPlayer(player: player).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("Start") { go(0) }.tint(.gray)
                    ForEach(sections) { s in
                        if let t = s.at { Button("\(s.n)") { go(t) }.tint(CourseMap.color(s)).accessibilityLabel("Corner \(s.n)") }
                    }
                }
                .buttonStyle(.bordered).monospacedDigit()
            }
        }
        .task(id: url) {
            player = AVPlayer(url: url)
            player?.isMuted = true
            go(0, play: false)
        }
        .onDisappear { player?.pause() }
    }

    /// A second early, to see the way in.
    private func go(_ t: Double, play: Bool = true) {
        player?.seek(to: CMTime(seconds: max(0, start + t - 1), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if play { player?.play() }
    }
}
