import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @State private var selection = 0

    var body: some View {
        ZStack {
            Color(hex: "#0A0A0F").ignoresSafeArea()

            TabView(selection: $selection) {
                NavigationStack {
                    HomeView()
                        .mediaDestinations()
                }
                .tabItem { Label("Inicio", systemImage: "house.fill") }
                .tag(0)

                NavigationStack {
                    ExploreView()
                        .mediaDestinations()
                }
                .tabItem { Label("Explorar", systemImage: "square.grid.2x2.fill") }
                .tag(1)

                NavigationStack {
                    SearchView()
                        .mediaDestinations()
                }
                .tabItem { Label("Buscar", systemImage: "magnifyingglass") }
                .tag(2)

                NavigationStack {
                    LibraryView()
                        .mediaDestinations()
                }
                .tabItem { Label("Biblioteca", systemImage: "books.vertical.fill") }
                .tag(3)
            }
            .safeAreaInset(edge: .bottom) {
                MiniPlayer()
            }
        }
        .fullScreenCover(isPresented: $app.isPlayerPresented) {
            PlayerView()
        }
        .sheet(isPresented: $app.showSettings) {
            SettingsView()
        }
    }
}
