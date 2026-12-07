import SwiftUI

@main
struct OpenTuneApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.settings)
                .environmentObject(app.library)
                .environmentObject(app.player)
                .tint(app.settings.accent)
                .preferredColorScheme(.dark)
        }
    }
}
