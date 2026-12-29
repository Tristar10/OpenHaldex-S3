import AVFoundation
import CoreImage
import SwiftUI

/// Writes a run's video with the overlay in it, from 3 s before the start line to 3 s
/// after the finish.
@MainActor
final class OverlayExport: ObservableObject {
    enum Phase: Equatable { case idle, working(Double), done(URL), failed(String) }
    @Published private(set) var phase = Phase.idle
    private var task: Task<Void, Never>?

    /// `start`: where the run starts in the clip, in seconds.
    func start(video: URL, start: Double, data: OverlayData, format: Overlay.Format, parts: Set<Overlay.Part>, name: String) {
        cancel()
        phase = .working(0)
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            let end: Phase
            do {
                end = .done(try await Self.write(video, start, data, format, parts, name) { p in
                    if let self, case .working = self.phase, !Task.isCancelled { self.phase = .working(p) }
                })
            } catch { end = .failed("The video couldn't be made: \(error.localizedDescription)") }
            guard let self, !Task.isCancelled else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            self.phase = end
        }
    }
    func cancel() {
        guard case .working = phase else { phase = .idle; return }
        task?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .idle
    }

    private struct Problem: LocalizedError { var errorDescription: String? }

    private static func write(_ video: URL, _ start: Double, _ data: OverlayData, _ format: Overlay.Format, _ parts: Set<Overlay.Part>,
                              _ name: String, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: video), length = try await asset.load(.duration).seconds
        let from = max(0, start - 3), to = min(length, start + data.time + 3)
        guard to > from + 1 else { throw Problem(errorDescription: "The clip doesn't cover this run.") }

        let size = CGSize(width: format.size.w, height: format.size.h), hole = format.video
        let frames = try await AVMutableVideoComposition.videoComposition(with: asset) { @Sendable request in
            // Fill the video's part of the picture, cutting off what sticks out. y runs up here.
            let s = request.sourceImage.extent, k = max(hole.w / s.width, hole.h / s.height)
            let place = CGRect(x: 0, y: size.height - hole.h, width: hole.w, height: hole.h)
            let picture = request.sourceImage
                .transformed(by: CGAffineTransform(translationX: -s.midX, y: -s.midY)
                    .concatenating(CGAffineTransform(scaleX: k, y: k))
                    .concatenating(CGAffineTransform(translationX: place.midX, y: place.midY)))
                .cropped(to: place)
            let shapes = Overlay.shapes(data, data.frame(at: request.compositionTime.seconds - start), format, parts: parts)
            guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return request.finish(with: Problem(errorDescription: "Out of memory."))
            }
            c.translateBy(x: 0, y: size.height)
            c.scaleBy(x: 1, y: -1)
            OverlayPainter.draw(shapes, in: c)
            guard let top = c.makeImage() else { return request.finish(with: Problem(errorDescription: "Out of memory.")) }
            let back = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
            request.finish(with: CIImage(cgImage: top).composited(over: picture).composited(over: back), context: nil)
        }
        frames.renderSize = size
        // Phones and social media expect ordinary colors, also when the camera films in HDR.
        frames.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        frames.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        frames.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw Problem(errorDescription: "This phone can't write the video.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("overlay", isDirectory: true)
        // One at a time: the last one has been shared by now, or isn't wanted.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = folder.appendingPathComponent(name + ".mp4")
        export.outputURL = out
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        export.videoComposition = frames
        export.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))

        let watch = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(export.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { watch.cancel() }
        await withTaskCancellationHandler { await export.export() } onCancel: { export.cancelExport() }
        guard export.status == .completed else { throw export.error ?? Problem(errorDescription: "It was stopped.") }
        return out
    }
}

/// Choose what goes in, make the video, share it.
struct OverlayExportView: View {
    let session: TrackSession
    let run: SavedRun
    let data: OverlayData
    let name: String
    @ObservedObject private var clips: ClipFetcher
    @StateObject private var export = OverlayExport()
    @State private var format = Overlay.Format.wide
    @AppStorage(OverlayPrefs.hidden) private var hidden = ""
    @Environment(\.dismiss) private var dismiss

    init(session: TrackSession, run: SavedRun, data: OverlayData, name: String) {
        self.session = session
        self.run = run
        self.data = data
        self.name = name
        clips = session.clips
    }

    private var full: Bool { session.fullVideo(run) != nil }

    var body: some View {
        NavigationStack {
            ThemedList {
                Section {
                    Picker("Shape", selection: $format) {
                        Text("Wide").tag(Overlay.Format.wide)
                        Text("Vertical").tag(Overlay.Format.tall)
                    }
                    .pickerStyle(.segmented)
                    preview
                } footer: { Text(format == .tall ? "For Reels, Shorts and TikTok. The sides of the video are cut off." : "For YouTube and for watching on a TV.") }
                OverlayParts(hidden: $hidden)
                Section {
                    if full { Label("Full quality from the camera", systemImage: "checkmark").foregroundStyle(Theme.cyan) } else {
                        ClipProgress(clips: clips)
                        if !clips.busy { Button("Get the full quality video from the Osmo") { session.getFullVideo(run.id) }.disabled(!session.canGetClips) }
                    }
                } footer: { if !full { Text("Without it, the video is made from the small 720p copy. The full one is large and takes longer.") } }
                Section {
                    switch export.phase {
                    case .working(let p):
                        ProgressView(value: p) { Text("Making the video") }
                        Button("Cancel") { export.cancel() }
                    case .done(let url):
                        ShareLink(item: url) { Label("Share or save", systemImage: "square.and.arrow.up").font(.headline) }
                    default:
                        if case .failed(let why) = export.phase { Text(why).font(.callout).foregroundStyle(.yellow) }
                        Button("Make the video") { make() }.font(.headline).disabled(clips.busy)
                    }
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .onChange(of: format) { _, _ in export.cancel() }
        .onChange(of: hidden) { _, _ in export.cancel() }
        .onDisappear { export.cancel() }
    }

    private var preview: some View {
        Canvas { g, size in
            let k = size.width / format.size.w
            g.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: format.video.h * k)), with: .color(.gray.opacity(0.35)))
            g.withCGContext { c in
                c.scaleBy(x: k, y: k)
                OverlayPainter.draw(Overlay.shapes(data, data.frame(at: data.time / 2), format, parts: OverlayPrefs.parts(hidden: hidden)), in: c)
            }
        }
        .aspectRatio(format.size.w / format.size.h, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .frame(maxHeight: 380).frame(maxWidth: .infinity)
        .accessibilityLabel("Preview of the overlay")
    }

    private func make() {
        guard let v = session.fullVideo(run) ?? session.video(run) else { return }
        export.start(video: v.url, start: v.start, data: data, format: format, parts: OverlayPrefs.parts(hidden: hidden), name: name)
    }
}

/// Which gauges are on.
struct OverlayParts: View {
    @Binding var hidden: String
    var body: some View {
        Section {
            ForEach(Overlay.Part.allCases, id: \.self) { p in
                Toggle(Self.name(p), isOn: Binding { OverlayPrefs.parts(hidden: hidden).contains(p) } set: { _ in hidden = OverlayPrefs.toggled(p, in: hidden) })
            }
        }
    }
    private static func name(_ p: Overlay.Part) -> String {
        switch p {
        case .time: return "Time and gap"
        case .dash: return "Speed and car"
        case .g: return "G-force"
        case .map: return "Course map"
        case .line: return "Ideal line"
        }
    }
}
