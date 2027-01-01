import SwiftUI

/// How close the car came to the cones from the course walk: first where this run was
/// wider than the best one, then all of them.
struct ConeSection: View {
    let run: SavedRun
    let runs: [SavedRun]
    let walk: WalkedPath
    @State private var passes: [SavedRun.ConePass] = []
    @State private var walls: [SavedRun.ConePass] = []

    private struct Key: Equatable { let run: String, runs: [String], cones: [CourseMark] }

    var body: some View {
        // Within 2 ft is GPS, not driving.
        let wrong = passes.indices.filter { passes[$0].wrong }
        let wide = passes.indices.filter { passes[$0].wider > 0.6 }.sorted { passes[$0].wider > passes[$1].wider }.prefix(3)
        Section {
            if !wrong.isEmpty {
                Label("Passed on the other side than you recorded: cone \(wrong.map { "\($0 + 1)" }.joined(separator: ", "))", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.yellow)
            }
            ForEach(wide, id: \.self) { ConeRow(number: $0 + 1, note: note($0), pass: passes[$0]) }
            ForEach(walls.indices, id: \.self) { ConeRow(number: $0 + 1, note: "Wall \($0 + 1), closest point", pass: walls[$0]) }
            if !walk.marks.isEmpty { NavigationLink("All \(walk.marks.count) cones") {
                ThemedList {
                    Section {
                        ForEach(passes.indices, id: \.self) { ConeRow(number: $0 + 1, note: note($0), pass: passes[$0]) }
                    } footer: { footer }
                }
                .navigationTitle("Cones")
            } }
        } header: { SectionTitle(wide.isEmpty ? "Cones" : "Wider than your best run").textCase(nil) } footer: { footer }
        .task(id: Key(run: run.id, runs: runs.map { "\($0.id)\($0.skip)" }, cones: walk.marks)) {
            passes = SavedRun.conePasses(walk, run: run, runs: runs)
            walls = SavedRun.wallPasses(walk, run: run, runs: runs)
        }
    }

    private func note(_ i: Int) -> String { walk.marks.indices.contains(i) ? walk.marks[i].note : "" }

    private var footer: some View {
        Text("Distance from the side of the car. On the walk, the Dragy knew its position to within \(WalkMap.feet(walk.accuracy)), so compare runs with each other and don't count inches.")
    }
}

private struct ConeRow: View {
    let number: Int
    let note: String
    let pass: SavedRun.ConePass

    var body: some View {
        HStack {
            Text("\(number)").font(.callout.bold().monospacedDigit()).foregroundStyle(.orange).frame(width: 28)
            VStack(alignment: .leading) {
                Text(note.isEmpty ? "Cone \(number)" : note).font(.callout)
                if let s = pass.side { Text(s == .left ? "on your left" : "on your right").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(pass.gap.map(WalkMap.feet) ?? "no GPS").monospacedDigit()
                if let b = pass.best { Text("best run \(WalkMap.feet(b))").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
