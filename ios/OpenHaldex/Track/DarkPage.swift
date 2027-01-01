import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Black while nobody looks at the phone during a session: on an OLED screen that takes almost no power,
/// so the phone stays cooler. A touch brings the page back.
struct DarkPage: View {
    @ObservedObject var session: TrackSession
    @ObservedObject private var gps: GpsLink
    @ObservedObject private var camera: OsmoLink

    init(session: TrackSession) {
        self.session = session
        gps = session.gps
        camera = session.camera
    }

    var body: some View {
        if session.dark {
            VStack(spacing: 10) {
                Text(session.onCourse ? "On course" : "Ready for run \(session.runs.count + 1)").font(.title2.bold()).foregroundStyle(.white.opacity(0.45))
                if gps.state != .ready || gps.shown?.good != true { Text("No GPS position").foregroundStyle(.yellow) }
                if session.autoCamera, camera.state != .ready, !camera.asleep, !session.clips.busy { Text("The Osmo isn't connected").foregroundStyle(.yellow) }
                if let w = session.heat.warning(charging: session.charging) { Text(w).multilineTextAlignment(.center).foregroundStyle(.orange) }
                Text("Tap to show the page").font(.footnote).foregroundStyle(.white.opacity(0.3))
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
            .statusBarHidden()
            .contentShape(Rectangle())
            .onTapGesture { session.touched() }
            .accessibilityAddTraits(.isButton)
        }
    }
}

/// Notices every touch in the app's window without taking any.
final class TouchWatch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var onTouch: () -> Void = {}

    static func attach(_ onTouch: @escaping () -> Void) -> TouchWatch? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) else { return nil }
        let w = TouchWatch(target: nil, action: nil)
        w.onTouch = onTouch
        w.delegate = w
        w.cancelsTouchesInView = false
        w.delaysTouchesEnded = false
        window.addGestureRecognizer(w)
        return w
    }
    func detach() { view?.removeGestureRecognizer(self) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch()
        state = .failed
    }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }
}
