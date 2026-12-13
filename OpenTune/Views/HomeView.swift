import SwiftUI

// MARK: - Feed (Home / Explore)

struct PageFeed: View {
    let title: String
    var greeting: Bool = false
    let loader: () async throws -> Page

    @EnvironmentObject private var app: AppState
    @State private var page: Page?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if greeting {
                    greetingHeader
                }

                if let error {
                    ErrorBanner(message: error) { Task { await load() } }
                }

                if let page {
                    ForEach(page.shelves) { shelf in
                        ShelfView(shelf: shelf)
                    }

                    if page.continuation != nil {
                        loadMoreSentinel
                    }
                } else if isLoading {
                    loadingPlaceholder
                } else if error == nil {
                    EmptyState(symbol: "wifi.exclamationmark",
                               title: "Aquí no hay nada todavía",
                               message: "Desliza hacia abajo para recargar o revisa tu conexión.")
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    app.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Ajustes")
            }
        }
        .refreshable { await load() }
        .task {
            if page == nil { await load() }
        }
    }

    private var greetingHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(timeGreeting)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("Mierdify")
                .font(.largeTitle.weight(.heavy))
        }
        .padding(.horizontal, 16)
    }

    private var timeGreeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 0..<6: return "Escuchando de madrugada"
        case 6..<12: return "Buenos días"
        case 12..<18: return "Buenas tardes"
        default: return "Buenas noches"
        }
    }

    private var loadMoreSentinel: some View {
        HStack {
            Spacer()
            ProgressView().padding()
            Spacer()
        }
        .onAppear {
            Task { await loadMore() }
        }
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 14) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.06))
                        .frame(width: 148, height: 148)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)).frame(height: 12)
                        RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.05)).frame(width: 90, height: 10)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 8)
        .redacted(reason: .placeholder)
    }

    @MainActor
    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        do {
            page = try await loader()
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    @MainActor
    private func loadMore() async {
        guard let page, !isLoadingMore, let token = page.continuation else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = try await InnerTube.shared.nextPage(of: page)
            guard next.continuation != token else { return }
            let known = Set(page.shelves.map(\.title))
            var merged = page
            merged.continuation = next.continuation
            merged.shelves.append(contentsOf: next.shelves.filter { !known.contains($0.title) })
            self.page = merged
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct HomeView: View {
    var body: some View {
        PageFeed(title: "Mierdify", greeting: true) {
            try await InnerTube.shared.home()
        }
    }
}

struct ExploreView: View {
    var body: some View {
        PageFeed(title: "Explorar") {
            try await InnerTube.shared.explore()
        }
    }
}

// MARK: - Detail

struct DetailScreen: View {
    let ref: MediaRef

    @EnvironmentObject private var player: PlayerEngine
    @State private var page: Page?
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let error {
                    ErrorBanner(message: error) { Task { await load() } }
                }

                if let page {
                    if let header = page.header {
                        headerView(header)
                    }
                    actionRow

                    ForEach(page.shelves) { shelf in
                        ShelfView(shelf: shelf, songContext: songs)
                    }
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else {
                    EmptyState(symbol: "questionmark.circle", title: "No hay nada que mostrar")
                }
            }
            .padding(.vertical, 16)
        }
        .navigationTitle(page?.header?.title ?? ref.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if page == nil { await load() }
        }
        .refreshable { await load() }
    }

    private var songs: [Song] {
        page?.allItems.compactMap(\.song) ?? []
    }

    private func headerView(_ header: PageHeader) -> some View {
        VStack(spacing: 12) {
            ArtworkView(url: header.artwork, cornerRadius: ref.kind == .artist ? 90 : 14)
                .frame(width: 200, height: 200)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)

            VStack(spacing: 6) {
                Text(header.title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                if let subtitle = header.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
            }
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
    }

    private var actionRow: some View {
        HStack(spacing: 12) {
            Button {
                guard !songs.isEmpty else { return }
                player.playSongs(songs)
            } label: {
                Label("Reproducir", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
            }
            .buttonStyle(.borderedProminent)

            Button {
                guard !songs.isEmpty else { return }
                if !player.isShuffleOn { player.toggleShuffle() }
                player.playSongs(songs.shuffled())
            } label: {
                Label("Aleatorio", systemImage: "shuffle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
            }
            .buttonStyle(.bordered)
        }
        .disabled(songs.isEmpty)
        .padding(.horizontal, 16)
    }

    @MainActor
    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        do {
            var browseId = ref.id
            if ref.kind == .playlist, !browseId.hasPrefix("VL"), !browseId.hasPrefix("FE") {
                browseId = "VL" + browseId
            }
            page = try await InnerTube.shared.browse(browseId)
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - Navigation plumbing

struct PlaylistRoute: Hashable {
    let id: UUID
}

struct DestinationView: View {
    let ref: MediaRef

    var body: some View {
        DetailScreen(ref: ref)
    }
}

extension View {
    func mediaDestinations() -> some View {
        navigationDestination(for: MediaRef.self) { ref in
            DestinationView(ref: ref)
        }
        .navigationDestination(for: PlaylistRoute.self) { route in
            LocalPlaylistScreen(playlistID: route.id)
        }
        .navigationDestination(for: LibraryRoute.self) { route in
            LibraryRouteDestination(route: route)
        }
    }
}
