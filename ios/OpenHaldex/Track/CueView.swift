import AVFoundation
import SwiftUI

/// Plays the tones, also with the phone on silent and over music.
@MainActor
final class CuePlayer {
    private var players: [CueAction: AVAudioPlayer] = [:]

    /// Loads everything ahead of time, so nothing is slow in the middle of a run.
    func prepare() {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, options: [.mixWithOthers])
        try? audio.setActive(true)
        for a in CueAction.allCases where players[a] == nil { players[a] = try? AVAudioPlayer(data: CueTone.wav(a)) }
        players.values.forEach { $0.prepareToPlay() }
    }
    func play(_ a: CueAction) {
        if players.isEmpty { prepare() }
        guard let p = players[a] else { return }
        p.currentTime = 0
        p.play()
    }
    func stop() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }

    /// Car Bluetooth is late by a good part of a second; the phone's speaker isn't.
    var delay: Double { min(0.6, AVAudioSession.sharedInstance().outputLatency) }
}

extension CueAction {
    var word: String {
        switch self {
        case .brake: return "BRAKE"
        case .wait: return "WAIT"
        case .release: return "OFF BRAKE"
        case .gas: return "GAS"
        }
    }
    var symbol: String {
        switch self {
        case .brake: return "exclamationmark.octagon.fill"
        case .wait: return "hourglass"
        case .release: return "arrow.up.right"
        case .gas: return "arrow.up"
        }
    }
    var color: Color {
        switch self {
        case .brake: return Color(red: 0.90, green: 0.05, blue: 0.10)
        case .wait: return Color(red: 1.00, green: 0.80, blue: 0.00)
        case .release: return Color(red: 0.10, green: 0.35, blue: 1.00)
        case .gas: return Color(red: 0.00, green: 0.75, blue: 0.25)
        }
    }
    var ink: Color { self == .brake || self == .release ? .white : .black }
    var meaning: String {
        switch self {
        case .brake: return "Brake here, sooner than last time"
        case .wait: return "Not yet, brake later than last time"
        case .release: return "Come off the brake sooner"
        case .gas: return "Get to power here"
        }
    }
}

/// The whole screen in one color, readable without looking straight at it.
struct CueOverlay: View {
    @ObservedObject var session: TrackSession

    var body: some View {
        if let a = session.cueShown {
            GeometryReader { g in
                VStack(spacing: 24) {
                    Image(systemName: a.symbol).font(.system(size: min(g.size.width, g.size.height) * 0.5, weight: .black))
                    Text(a.word).font(.system(size: 90, weight: .black, design: .rounded)).lineLimit(1).minimumScaleFactor(0.4)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(a.ink)
            }
            .background(a.color.ignoresSafeArea())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// In grid: what the next run will say, to hear and to turn off.
struct CueSection: View {
    @ObservedObject var session: TrackSession

    var body: some View {
        Section {
            Toggle("Cues during the run", isOn: Binding(get: { session.cuesOn }, set: { session.setCues($0) }))
            if session.cuesOn {
                if let cues = session.cuePlan?.cues, !cues.isEmpty {
                    ForEach(cues) { c in
                        HStack(spacing: 12) {
                            Button { session.preview(c.action) } label: {
                                Image(systemName: c.action.symbol).font(.title2.bold()).foregroundStyle(c.action.ink)
                                    .frame(width: 48, height: 48).background(c.action.color, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play \(c.action.word)")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Corner \(c.corner): \(c.action.meaning.lowercased())").font(.callout.bold())
                                Text("\(c.why) Lost \(String(format: "%.2f", c.loss)) s.").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("On", isOn: Binding(get: { !session.cuesMuted.contains(c.id) }, set: { session.mute(c.id, !$0) })).labelsHidden()
                        }
                    }
                } else {
                    Text(session.runs.count < 2 ? "Cues start once you have two runs to compare." : "Nothing in your last run that a cue would fix.")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(CueAction.allCases, id: \.self) { a in
                        Button { session.preview(a) } label: { Label(a.meaning, systemImage: a.symbol) }.foregroundStyle(.primary)
                    }
                }
            }
        } header: { SectionTitle("Next run").textCase(nil) } footer: {
            Text("A tone and a full-screen color about 1.5 s before the spot. Take it as a heads-up, not as the exact point: GPS can be off by a few feet. The Solo rules let data systems only display and record during a run (13.2.B), and it isn't clear that cues are allowed. Ask the chief steward before a points event, or leave this off.")
        }
    }
}
