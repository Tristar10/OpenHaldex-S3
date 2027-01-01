import AVFoundation
import Security
import UIKit

/// The person's own Claude API key. It stays in this iPhone's keychain and goes only to api.anthropic.com.
enum ClaudeKey {
    private static let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "OpenHaldex Claude API"]

    static var value: String? {
        var q = item
        q[kSecReturnData] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    @discardableResult static func save(_ key: String?) -> Bool {
        SecItemDelete(item as CFDictionary)
        guard let key, !key.isEmpty else { return true }
        var q = item
        q[kSecValueData] = Data(key.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// Takes pictures out of the videos and asks Claude about them.
enum VideoCoach {
    struct Clip { var url: URL, start: Double }

    private static func pictures(_ report: CoachReport, run: String, clips: [String: Clip]) async throws -> [(look: VideoCoachRequest.Look, jpegs: [Data])] {
        var pictures: [(look: VideoCoachRequest.Look, jpegs: [Data])] = []
        for look in VideoCoachRequest.looks(report, run: run, hasVideo: { clips[$0] != nil }) {
            guard let c = clips[look.run] else { continue }
            pictures.append((look, await jpegs(c, look.times)))
        }
        guard pictures.contains(where: { !$0.look.best && !$0.jpegs.isEmpty }) else {
            throw VideoCoachRequest.Failure(text: "No usable pictures in this run's video.")
        }
        return pictures
    }

    /// One file with the question, the numbers and the pictures, to share with the Claude app.
    static func file(_ report: CoachReport, run: String, cones: Int, course: [VideoCoachRequest.Cone], clips: [String: Clip], name: String) async throws -> URL {
        let looks = try await pictures(report, run: run, clips: clips).filter { !$0.jpegs.isEmpty }
        let text = try VideoCoachRequest.page(facts: VideoCoachRequest.facts(report, cones: cones, course: course))
        let page = CGRect(x: 0, y: 0, width: 1400, height: 880), edge = 20.0
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = folder.appendingPathComponent(name + ".pdf")
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: out) { pdf in
            // As many pages as the text needs.
            let store = NSTextStorage(string: text, attributes: [.font: UIFont.systemFont(ofSize: 17)]), layout = NSLayoutManager()
            store.addLayoutManager(layout)
            var done = 0
            repeat {
                let box = NSTextContainer(size: page.insetBy(dx: edge, dy: edge).size)
                layout.addTextContainer(box)
                let glyphs = layout.glyphRange(for: box)
                pdf.beginPage()
                layout.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: edge, y: edge))
                guard glyphs.length > 0 else { break }
                done = NSMaxRange(glyphs)
            } while done < layout.numberOfGlyphs
            for l in looks {
                pdf.beginPage()
                (l.look.name + ", in order" as NSString).draw(at: CGPoint(x: edge, y: 8), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26)])
                for (i, d) in l.jpegs.enumerated() {
                    guard let p = UIImage(data: d), p.size.width > 0 else { continue }
                    let w = (page.width - 3 * edge) / 2, h = (page.height - 48 - 2 * edge) / 2, k = min(w / p.size.width, h / p.size.height)
                    p.draw(in: CGRect(x: edge + Double(i % 2) * (w + edge), y: 48 + Double(i / 2) * (h + edge), width: p.size.width * k, height: p.size.height * k))
                }
            }
        }
        return out
    }

    static func ask(_ report: CoachReport, run: String, cones: Int, course: [VideoCoachRequest.Cone], clips: [String: Clip], key: String) async throws -> VideoAdvice {
        let pictures = try await pictures(report, run: run, clips: clips)
        var q = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        q.httpMethod = "POST"
        q.httpBody = try VideoCoachRequest.body(facts: VideoCoachRequest.facts(report, cones: cones, course: course), pictures: pictures)
        q.setValue("application/json", forHTTPHeaderField: "content-type")
        q.setValue(key, forHTTPHeaderField: "x-api-key")
        q.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        q.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        do { return try await send(q) } catch let e as VideoCoachRequest.Failure where e.again {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return try await send(q)
        }
    }

    private static let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        // Right after a clip the phone may still be changing networks.
        c.waitsForConnectivity = true
        c.timeoutIntervalForRequest = 180
        c.timeoutIntervalForResource = 240
        return URLSession(configuration: c)
    }()

    private static func send(_ q: URLRequest) async throws -> VideoAdvice {
        do {
            let (data, r) = try await web.data(for: q)
            return try VideoCoachRequest.answer(data, status: (r as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is URLError {
            try Task.checkCancellation()
            throw VideoCoachRequest.Failure(text: "No connection to Claude. The advice above still counts.")
        }
    }

    private static func jpegs(_ c: Clip, _ times: [Double]) async -> [Data] {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: c.url))
        g.appliesPreferredTrackTransform = true
        // The small copy is 1280 x 720 already. About 1,200 tokens each.
        g.maximumSize = CGSize(width: 1280, height: 1280)
        g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
        g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
        var out: [Data] = []
        for t in times {
            guard let i = try? await g.image(at: CMTime(seconds: max(0, c.start + t), preferredTimescale: 600)).image,
                  let d = UIImage(cgImage: i).jpegData(compressionQuality: 0.7) else { continue }
            out.append(d)
        }
        return out
    }
}
