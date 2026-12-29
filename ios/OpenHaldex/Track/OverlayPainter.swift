import CoreText
import SwiftUI

/// Draws the overlay's shapes with Core Graphics: the same code for the player and for
/// exported videos. y runs down, as in the shapes.
enum OverlayPainter {
    static func draw(_ shapes: [OverlayShape], in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for s in shapes {
            switch s {
            case .line(let p, let ink, let width):
                c.setStrokeColor(color(ink))
                c.setLineWidth(width)
                c.addLines(between: p.map { CGPoint(x: $0.x, y: $0.y) })
                c.strokePath()
            case .area(let p, let ink):
                c.setFillColor(color(ink))
                c.addLines(between: p.map { CGPoint(x: $0.x, y: $0.y) })
                c.closePath()
                c.fillPath()
            case .box(let x, let y, let w, let h, let r, let fill, let edge, let width):
                let q = min(r, w / 2, h / 2), path = CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: q, cornerHeight: q, transform: nil)
                if let fill { c.setFillColor(color(fill)); c.addPath(path); c.fillPath() }
                if let edge { c.setStrokeColor(color(edge)); c.setLineWidth(width); c.addPath(path); c.strokePath() }
            case .disc(let p, let r, let ink):
                c.setFillColor(color(ink))
                c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            case .text(let text, let x, let y, let size, let anchor, let ink):
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    .init(kCTFontAttributeName as String): CTFontCreateWithFontDescriptor(face, size, nil),
                    .init(kCTForegroundColorAttributeName as String): color(ink),
                ]))
                let w = anchor == .left ? 0 : CTLineGetTypographicBounds(line, nil, nil, nil)
                c.textPosition = CGPoint(x: x - (anchor == .middle ? w / 2 : w), y: y)
                CTLineDraw(line, c)
            }
        }
    }

    private static func color(_ i: OverlayInk) -> CGColor { CGColor(srgbRed: i.r, green: i.g, blue: i.b, alpha: i.a) }

    /// Barlow Condensed, with digits of one width so the clock doesn't shake.
    private static let face: CTFontDescriptor = {
        var base = CTFontDescriptorCreateWithNameAndSize("HelveticaNeue-CondensedBold" as CFString, 0)
        if let url = Bundle.main.url(forResource: "BarlowCondensed-BoldItalic", withExtension: "ttf"),
           let data = try? Data(contentsOf: url), let d = CTFontManagerCreateFontDescriptorFromData(data as CFData) { base = d }
        let tabular: [CFString: Any] = [kCTFontOpenTypeFeatureTag: "tnum", kCTFontOpenTypeFeatureValue: 1]
        return CTFontDescriptorCreateCopyWithAttributes(base, [kCTFontFeatureSettingsAttribute: [tabular]] as CFDictionary)
    }()
}

/// What the person chose for the overlay. Kept for all runs.
enum OverlayPrefs {
    static let show = "overlayShow", hidden = "overlayHidden", shift = "overlayShift"
    static func parts(hidden: String) -> Set<Overlay.Part> {
        Set(Overlay.Part.allCases).subtracting(hidden.split(separator: ",").compactMap { Overlay.Part(rawValue: String($0)) })
    }
    static func toggled(_ p: Overlay.Part, in hidden: String) -> String {
        var h = Set(hidden.split(separator: ",").map(String.init))
        if h.remove(p.rawValue) == nil { h.insert(p.rawValue) }
        return h.sorted().joined(separator: ",")
    }
}

/// The overlay on a playing video.
struct OverlayView: View {
    let data: OverlayData
    /// Seconds since the start line in the picture on screen.
    let time: () -> Double
    @AppStorage(OverlayPrefs.hidden) private var hidden = ""

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
            Canvas { g, size in
                _ = tick.date
                let f = Overlay.Format.small, k = min(size.width / f.size.w, size.height / f.size.h)
                g.withCGContext { c in
                    c.translateBy(x: (size.width - f.size.w * k) / 2, y: (size.height - f.size.h * k) / 2)
                    c.scaleBy(x: k, y: k)
                    OverlayPainter.draw(Overlay.shapes(data, data.frame(at: time()), f, parts: OverlayPrefs.parts(hidden: hidden)), in: c)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
