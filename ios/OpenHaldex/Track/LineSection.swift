import SwiftUI

/// Where another line would gain the most, by the model in IdealLine.
struct LineSection: View {
    let line: IdealLine
    let follow: IdealLine.Follow
    let sections: [CoachReport.Section]
    let walk: WalkedPath?

    var body: some View {
        let tips = line.tips(follow, sections: sections)
        Section {
            ValueRow("Ideal line, same grip", TrackView.time(line.time))
            if tips.isEmpty { Text("This run's line is close to it in every corner.").foregroundStyle(.secondary) }
            ForEach(tips) { t in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Corner \(t.corner)").font(.caption.bold()).foregroundStyle(.green)
                        Spacer()
                        Text(String(format: "about %.1f s", t.seconds)).font(.callout.monospacedDigit())
                    }
                    Text(t.title).font(.title3.bold())
                    Text(t.detail).font(.callout).foregroundStyle(.secondary)
                    LineMap(line: line, follow: follow, range: t.range, walk: walk).frame(height: 170)
                }
                .padding(.vertical, 2)
            }
        } header: {
            SectionTitle("Ideal line").textCase(nil)
        } footer: {
            Text("A calculation, not a promise. It uses the grip of your best run and stays near where you have driven. It knows only the cones and walls you recorded, so check for gates it may not know.")
        }
    }
}

/// One corner from above, driving upwards: the ideal line in green, the run in white.
struct LineMap: View {
    let line: IdealLine
    let follow: IdealLine.Follow
    let range: ClosedRange<Int>
    let walk: WalkedPath?

    var body: some View {
        Canvas { ctx, size in
            let a = max(0, range.lowerBound - 5), b = min(line.x.count - 1, range.upperBound + 5)
            guard b > a + 2, follow.x.count == line.x.count else { return }
            // The way through the corner lies along the wide side of the picture.
            let turn = atan2(line.y[b] - line.y[a], line.x[b] - line.x[a])
            func flat(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * cos(turn) + y * sin(turn), y: x * sin(turn) - y * cos(turn)) }
            let ideal = (a...b).map { flat(line.x[$0], line.y[$0]) }, mine = (a...b).map { flat(follow.x[$0], follow.y[$0]) }, all = ideal + mine
            let x0 = all.map(\.x).min()! - 2, x1 = all.map(\.x).max()! + 2, y0 = all.map(\.y).min()! - 2, y1 = all.map(\.y).max()! + 2
            let k = min(size.width / (x1 - x0), size.height / (y1 - y0))
            func at(_ p: CGPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + (p.x - (x0 + x1) / 2) * k, y: size.height / 2 + (p.y - (y0 + y1) / 2) * k)
            }
            func draw(_ p: [CGPoint], _ c: Color, _ w: Double) {
                var q = SwiftUI.Path()
                q.addLines(p.map(at))
                ctx.stroke(q, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            let zero = Gate(lat: line.lat, lon: line.lon, heading: 0)
            func ground(_ lat: Double, _ lon: Double) -> CGPoint {
                let p = zero.position(GPSFix(time: 0, lat: lat, lon: lon, speed: 0, heading: 0, hAcc: 0, sats: 0, good: true))
                return flat(p.across, p.along)
            }
            for w in walk?.walls ?? [] { draw(zip(w.lat, w.lon).map(ground), .orange, 4) }
            draw(mine, .white, 3)
            draw(ideal, .green, 3)
            for m in walk?.marks ?? [] {
                let q = at(ground(m.lat, m.lon))
                ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)), with: .color(.orange))
            }
            // Which way it goes.
            if let p = mine.first.map(at) { ctx.fill(SwiftUI.Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(.white)) }
        }
        .clipped()
        .accessibilityLabel("Your line in white and the ideal line in green, starting at the white dot")
    }
}
