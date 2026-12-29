import Foundation
import JavaScriptCore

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
        var id: Int { n }
    }
    /// Metres east and north of lat, lon.
    struct Path: Decodable, Equatable { var x: [Double], y: [Double], lat: Double, lon: Double }
    var error: String?
    var time: Double?, best: Double?, isBest: Bool?, ideal: Double?, score: Int?, compared: Int?
    var warnings: [String]?, plan: [Item]?, sections: [Section]?, path: Path?, cuePlan: CuePlan?
    var delta: RunDelta?
}

/// Runs coach.js, the same analysis as the web page, inside the app. No network.
enum CoachEngine {
    static func report(runs: [SavedRun], focus: String) async -> CoachReport? {
        await Task.detached(priority: .userInitiated) { () -> CoachReport? in
            guard let js = JSContext(),
                  let data = try? JSONSerialization.data(withJSONObject: runs.map { $0.coachRun() }) else { return nil }
            var failure: String?
            js.exceptionHandler = { _, e in failure = e?.toString() }
            for name in ["coach", "coach-bridge"] {
                guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
                      let code = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                js.evaluateScript(code)
            }
            let out = js.objectForKeyedSubscript("coachReport")?
                .call(withArguments: [String(decoding: data, as: UTF8.self), focus])
            if let failure { return CoachReport(error: "The analysis failed: \(failure)") }
            guard let text = out?.toString() else { return nil }
            return try? JSONDecoder().decode(CoachReport.self, from: Data(text.utf8))
        }.value
    }
}
