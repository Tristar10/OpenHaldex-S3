import Foundation

/// What Claude says after seeing pictures from a run's video. Saved with the run.
struct VideoAdvice: Codable, Equatable {
    struct Change: Codable, Equatable, Identifiable {
        var corner: Int, title: String, seen: String, next: String
        var id: Int { corner }
    }
    var summary: String
    var changes: [Change]
    /// What the pictures were not good enough for. Empty if nothing.
    var unclear: String
    /// Set by the app: about what the request cost in dollars.
    var cost: Double?
}

/// Builds the request to the Claude API and reads the answer. The network and the
/// pictures are in VideoCoach.
enum VideoCoachRequest {
    static let model = "claude-opus-5-6"
    /// Dollars per million tokens of that model (December 2026).
    static let priceIn = 4.0, priceOut = 20.0

    /// Pictures of one go through a corner. Seconds into the run.
    struct Look: Equatable {
        var corner: Int, best: Bool, run: String, times: [Double]
        var name: String { "Corner \(corner), " + (best ? "the faster run" : "this run") }
    }

    /// Four pictures: a little before the corner, on the way in, at the slowest point and at the end.
    /// A corner right after the start is slowest where it begins: then spread over the corner, not three of the same.
    static func times(at: Double, mid: Double, end: Double) -> [Double] {
        let mid = mid - at < 0.3 ? (at + end) / 2 : mid
        return [max(0, at - 0.5), (at + mid) / 2, mid, (mid + end) / 2].map { ($0 * 100).rounded() / 100 }
    }

    /// The three corners that lost the most, each next to the best go if that has a video too.
    /// Without anything to compare: the four slowest corners.
    static func looks(_ r: CoachReport, run: String, hasVideo: (String) -> Bool) -> [Look] {
        let all = (r.sections ?? []).filter { $0.at != nil && $0.mid != nil && $0.end != nil }
        let lost = all.filter { ($0.loss ?? 0) >= 0.06 && !$0.isBest }.sorted { $0.loss! > $1.loss! }.prefix(3)
        let pick = lost.isEmpty ? Array(all.sorted { ($0.slowest ?? 99) < ($1.slowest ?? 99) }.prefix(4)) : Array(lost)
        return pick.sorted { $0.n < $1.n }.flatMap { s -> [Look] in
            var out = [Look(corner: s.n, best: false, run: run, times: times(at: s.at!, mid: s.mid!, end: s.end!))]
            if let b = s.bestRun, b != run, hasVideo(b), let at = s.bestAt, let mid = s.bestMid, let end = s.bestEnd {
                out.append(Look(corner: s.n, best: true, run: b, times: times(at: at, mid: mid, end: end)))
            }
            return out
        }
    }

    private static let coach = """
    You coach an autocross driver between runs. The car is an all-wheel-drive Audi TT with a dual-clutch gearbox. \
    You get the run's measurements and pictures from the camera on the car, a few corners only. Where another \
    run was faster in a corner, its pictures from the same part of the corner follow.

    The driver reads this on a phone in grid with a few minutes left. Give one change, or two if both matter and \
    don't get in each other's way. Each has to be one thing to do with eyes, hands or feet at a place the driver \
    can recognize, such as a cone. Prefer what only the pictures show: where the car is relative to the \
    cones, how much room is left, how early the wheel turns, where the car points at the slowest point. The app \
    already gives its own advice from the measurements, listed as phoneAdvice. Agree with it, sharpen it, \
    or say why the pictures speak against it.

    Only describe what you can see. If the camera doesn't show the cones or the hands, say so and don't guess. \
    Never invent numbers: the measurements are the only numbers you have. Plain words, short sentences, feet and mph.
    """
    static let system = coach + """
    \n
    summary: one sentence. changes: one or two, "title" at most eight words, "seen" and "next" one or two short \
    sentences each. unclear: what the pictures don't show, one sentence, or empty.
    """

    /// The same request as the first page of a file to share with the Claude app.
    static func page(facts: [String: Any]) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys])
        return "Coach this autocross run\n\n" + coach + "\n\nThe pictures are on the next pages. Answer in a few short lines: for each change the corner, what you see, "
            + "and what to do on the next run.\n\nMeasurements of this run:\n" + String(decoding: json, as: UTF8.self)
    }

    /// The run in numbers. No position on Earth and no name of anyone.
    static func facts(_ r: CoachReport, cones: Int) -> [String: Any] {
        // As a decimal: a Double is written with all its digits, like 30.524999999999999.
        func number(_ v: Double, _ digits: Int) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.\(digits)f", v)) }
        func mph(_ v: Double) -> NSDecimalNumber { number(v * 2.23694, 1) }
        var out: [String: Any] = ["conesHit": cones]
        if let t = r.time { out["seconds"] = number(t, 3) }
        if let c = r.compared, c > 1 {
            out["runsCompared"] = c
            if let b = r.best { out["bestSeconds"] = number(b, 3) }
        } else { out["note"] = "First run on this course, nothing to compare with yet." }
        out["phoneAdvice"] = (r.plan ?? []).map { ["corner": $0.corner, "title": $0.title, "why": $0.why, "how": $0.how] as [String: Any] }
        out["corners"] = (r.sections ?? []).map { s -> [String: Any] in
            var c: [String: Any] = ["corner": s.n, "turn": s.turn, "bestOfAllRuns": s.isBest]
            if let l = s.loss { c["secondsLostToBest"] = number(l, 2) }
            if let v = s.slowest { c["slowestMph"] = mph(v) }
            if let v = s.bestSlowest { c["slowestMphOnBest"] = mph(v) }
            return c
        }
        return out
    }

    static func body(facts: [String: Any], pictures: [(look: Look, jpegs: [Data])]) throws -> Data {
        var content: [[String: Any]] = []
        for p in pictures where !p.jpegs.isEmpty {
            content.append(["type": "text", "text": "\(p.look.name), \(p.jpegs.count) pictures in order:"])
            content += p.jpegs.map { ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]] }
        }
        let json = try JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys])
        content.append(["type": "text", "text": "Measurements of this run:\n" + String(decoding: json, as: UTF8.self) + "\nWhat should the driver change on the next run?"])
        let text = ["type": "string"]
        let change: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["corner", "title", "seen", "next"],
                                     "properties": ["corner": ["type": "integer"], "title": text, "seen": text, "next": text]]
        let schema: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["summary", "changes", "unclear"],
                                     "properties": ["summary": text, "changes": ["type": "array", "items": change], "unclear": text]]
        return try JSONSerialization.data(withJSONObject: [
            "model": model, "max_tokens": 16000, "system": system, "fallbacks": "default",
            "output_config": ["effort": "medium", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": content]],
        ] as [String: Any])
    }

    struct Failure: Error, Equatable { var text: String, again = false }

    static func answer(_ data: Data, status: Int) throws -> VideoAdvice {
        struct Reply: Decodable {
            struct Block: Decodable { var type: String, text: String? }
            struct Usage: Decodable { var input_tokens: Int?, output_tokens: Int? }
            struct Problem: Decodable { var type: String?, message: String? }
            var content: [Block]?, stop_reason: String?, usage: Usage?, error: Problem?
        }
        let r = try? JSONDecoder().decode(Reply.self, from: data)
        guard status == 200, let r else {
            let said = r?.error?.message ?? ""
            if said.contains("credit balance") { throw Failure(text: "The API credits are used up. They come back with your next billing month.") }
            switch status {
            case 401, 403: throw Failure(text: "Claude doesn't accept the API key. Check it under Video coach.")
            case 429, 500...599: throw Failure(text: "Claude is busy. Try again in a minute.", again: true)
            default: throw Failure(text: said.isEmpty ? "Claude couldn't answer (\(status))." : "Claude couldn't answer: \(said)")
            }
        }
        switch r.stop_reason {
        case "end_turn": break
        case "schema_enforcement_failed", "max_tokens": throw Failure(text: "Claude's answer was incomplete. Try again.", again: true)
        default: throw Failure(text: "Claude didn't answer this one.")
        }
        guard let t = r.content?.last(where: { $0.type == "text" })?.text,
              var a = try? JSONDecoder().decode(VideoAdvice.self, from: Data(t.utf8)) else {
            throw Failure(text: "Claude's answer was incomplete. Try again.", again: true)
        }
        a.changes = Array(a.changes.prefix(2))
        a.cost = (Double(r.usage?.input_tokens ?? 0) * priceIn + Double(r.usage?.output_tokens ?? 0) * priceOut) / 1_000_000
        return a
    }
}
