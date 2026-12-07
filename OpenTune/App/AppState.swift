import SwiftUI

@MainActor
final class AppState: ObservableObject {
    let settings: SettingsStore
    let library: LibraryStore
    let player: PlayerEngine

    @Published var isPlayerPresented = false
    @Published var showSettings = false

    init() {
        let settings = SettingsStore()
        let library = LibraryStore()
        self.settings = settings
        self.library = library
        self.player = PlayerEngine(settings: settings, library: library)
    }
}
