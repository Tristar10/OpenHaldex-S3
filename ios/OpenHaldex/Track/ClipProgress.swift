import SwiftUI

/// What the video download is doing, and what the person has to do for it.
struct ClipProgress: View {
    @ObservedObject var clips: ClipFetcher

    var body: some View {
        switch clips.phase {
        case .idle: EmptyView()
        case .bluetooth: working("Asking the camera")
        case .approve: working("Accept the phone on the camera's screen")
        case .join(let name, let password):
            VStack(alignment: .leading, spacing: 8) {
                Text("Join the camera's Wi-Fi").font(.headline)
                Text("Open Settings, Wi-Fi, choose \(name) and paste the password. Then come back here. Later the phone should join by itself.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Copy password") { UIPasteboard.general.string = password }.buttonStyle(.bordered)
            }
            cancel
        case .listing: working("Looking for the clips")
        case .downloading(let n, let of, let full):
            if let p = clips.progress { ProgressView(value: min(1, p)) }
            working((full ? "Getting the full quality" : "Downloading the clip") + (of == 1 ? "" : ", \(n) of \(of)"))
        case .failed(let why): Text(why).font(.callout).foregroundStyle(.yellow)
        }
    }
    @ViewBuilder private func working(_ what: String) -> some View {
        HStack(spacing: 10) { ProgressView(); Text(what) }
        cancel
    }
    private var cancel: some View { Button("Cancel") { clips.cancel() } }
}
