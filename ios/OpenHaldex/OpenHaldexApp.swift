import SwiftUI

@main
struct OpenHaldexApp: App {
    @StateObject private var model = AppModel.shared
    @StateObject private var presets = PresetStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.api)
                .environmentObject(model.engine)
                .environmentObject(model.logger)
                .environmentObject(model.monitor)
                .environmentObject(presets)
                .preferredColorScheme(.dark)
        }
    }
}
