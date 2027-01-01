import Foundation

/// What the run coach says about one run (see coach-bridge.js).
struct CoachReport: Decodable, Equatable {
    struct Item: Decodable, Equatable, Identifiable {
        var corner: Int, loss: Double?, title: String, why: String, how: String
        var id: Int { corner }
    }
    struct Section: Decodable, Equatable, Identifiable {
        var n: Int, turn: String, loss: Double?, slowest: Double?, bestSlowest: Double?
        var isBest: Bool, x: Double, y: Double, from: Int, to: Int
        /// Seconds into the run.
        var at: Double?
        var bestRun: String?, bestAt: Double?
        /// Seconds into the run at the slowest point and at the end, and the same on the best go.
        var mid: Double?, end: Double?, bestMid: Double?, bestEnd: Double?
        var id: Int { n }
    }
    /// Metres east and north of lat, lon.
    struct Path: Decodable, Equatable { var x: [Double], y: [Double], lat: Double, lon: Double }
    var error: String?
    var time: Double?, best: Double?, isBest: Bool?, ideal: Double?, score: Int?, compared: Int?
    var warnings: [String]?, plan: [Item]?, sections: [Section]?, path: Path?, cuePlan: CuePlan?
    var delta: RunDelta?
}
