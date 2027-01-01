import SwiftUI

/// Claude's advice from the pictures of one run, and the key it needs.
struct VideoCoachSection: View {
    @ObservedObject var session: TrackSession
    let run: SavedRun
    @State private var key = ""
    @State private var hasKey = ClaudeKey.value != nil
    @State private var notSaved = false
    @State private var askRemove = false
    @State private var file: URL?

    var body: some View {
        Section {
            if let a = run.advice {
                Text(a.summary).font(.body.bold())
                ForEach(a.changes) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Corner \(c.corner)").font(.caption.bold()).foregroundStyle(Theme.cyan)
                        Text(c.title).font(.title3.bold())
                        Text(c.next)
                        Text(c.seen).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                if !a.unclear.isEmpty { Text(a.unclear).font(.footnote).foregroundStyle(.secondary) }
            }
            if session.asking == run.id {
                HStack { ProgressView(); Text("Claude is looking at the video").foregroundStyle(.secondary) }
            } else {
                if let p = session.askProblem, p.run == run.id { Text(p.text).font(.footnote).foregroundStyle(.yellow) }
                if hasKey { Button(run.advice == nil ? "Ask Claude about this video" : "Ask again") { session.askClaude(run.id) }.disabled(session.asking != nil) }
            }
            if let file { ShareLink(item: file) { Label("Share with the Claude app", systemImage: "square.and.arrow.up") } }
            if hasKey {
                Toggle("After each run", isOn: $session.askAfterRun)
                Button("Remove API key", role: .destructive) { askRemove = true }.font(.callout)
            } else {
                SecureField("Claude API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save key") {
                    hasKey = ClaudeKey.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                    notSaved = !hasKey
                    if hasKey { key = "" }
                }
                .disabled(!key.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("sk-ant-"))
                if notSaved { Text("The iPhone didn't save the key. Try again.").font(.footnote).foregroundStyle(.yellow) }
            }
        } header: {
            SectionTitle("Video coach").textCase(nil)
        } footer: {
            Text((run.advice?.cost).map { String(format: "This answer cost about $%.2f of API credit. ", $0) } ?? "")
            + Text("With an API key, Claude looks at each run by itself. Sharing with the Claude app needs no key and uses your Claude plan; the answer is then in that app. Either way, up to 24 pictures from this course's videos and the run's numbers go to Anthropic, without the location. With a key, it keeps them for up to 30 days. The key stays on this iPhone.")
        }
        .task(id: "\(run.id) \(run.start) \(run.finish) \(run.cones) \(session.runs.filter { $0.clip != nil }.count)") { file = await session.claudeFile(run.id) }
        .confirmationDialog("Remove the API key from this iPhone?", isPresented: $askRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { ClaudeKey.save(nil); hasKey = false }
        }
    }
}
