import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerEngine
    @State private var isCreatingPlaylist = false
    @State private var newPlaylistName = ""

    var body: some View {
        List {
            Section {
                NavigationLink(value: LibraryRoute.liked) {
                    LibraryRow(symbol: "heart.fill",
                               color: .pink,
                               title: "Liked songs",
                               detail: "\(library.likedSongs.count) songs")
                }
                NavigationLink(value: LibraryRoute.recent) {
                    LibraryRow(symbol: "clock.fill",
                               color: .orange,
                               title: "Recently played",
                               detail: "\(library.recent.count) songs")
                }
            }

            Section {
                if library.playlists.isEmpty {
                    Text("No playlists yet. Tap + to make one.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(library.playlists) { playlist in
                        NavigationLink(value: PlaylistRoute(id: playlist.id)) {
                            LibraryRow(symbol: "music.note.list",
                                       color: app.settings.accent,
                                       title: playlist.name,
                                       detail: "\(playlist.songs.count) songs")
                        }
                    }
                    .onDelete { offsets in
                        for offset in offsets {
                            if library.playlists.indices.contains(offset) {
                                library.delete(library.playlists[offset])
                            }
                        }
                    }
                }
            } header: {
                Text("Playlists")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    newPlaylistName = ""
                    isCreatingPlaylist = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New playlist")
            }
        }
        .alert("New playlist", isPresented: $isCreatingPlaylist) {
            TextField("Name", text: $newPlaylistName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                _ = library.createPlaylist(named: newPlaylistName)
            }
        }
        .mediaDestinations()
    }
}

struct LibraryRow: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

enum LibraryRoute: Hashable {
    case liked
    case recent
}

struct LikedSongsScreen: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine

    var body: some View {
        ScrollView {
            if library.likedSongs.isEmpty {
                EmptyState(symbol: "heart",
                           title: "No liked songs yet",
                           message: "Tap the heart on any song and it will show up here.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(library.likedSongs) { song in
                        SongRow(song: song, context: library.likedSongs)
                    }
                }
                .padding(.top, 8)
            }
        }
        .navigationTitle("Liked songs")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    guard !library.likedSongs.isEmpty else { return }
                    player.playSongs(library.likedSongs)
                } label: {
                    Image(systemName: "play.fill")
                }
                .disabled(library.likedSongs.isEmpty)
            }
        }
    }
}

struct RecentScreen: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        ScrollView {
            if library.recent.isEmpty {
                EmptyState(symbol: "clock", title: "Nothing played yet")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(library.recent) { song in
                        SongRow(song: song, context: library.recent)
                    }
                }
                .padding(.top, 8)
            }
        }
        .navigationTitle("Recently played")
    }
}

struct LocalPlaylistScreen: View {
    let playlistID: UUID

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine
    @State private var isRenaming = false
    @State private var draftName = ""

    private var playlist: UserPlaylist? { library.playlist(id: playlistID) }

    var body: some View {
        ScrollView {
            if let playlist {
                if playlist.songs.isEmpty {
                    EmptyState(symbol: "music.note.list",
                               title: "This playlist is empty",
                               message: "Add songs from the ••• menu of any track.")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(playlist.songs) { song in
                            SongRow(song: song, context: playlist.songs)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        library.remove(song, from: playlist)
                                    } label: {
                                        Label("Remove from playlist", systemImage: "minus.circle")
                                    }
                                }
                        }
                    }
                    .padding(.top, 8)
                }
            } else {
                EmptyState(symbol: "questionmark.circle", title: "Playlist not found")
            }
        }
        .navigationTitle(playlist?.name ?? "Playlist")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        guard let playlist, !playlist.songs.isEmpty else { return }
                        player.playSongs(playlist.songs)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    Button {
                        draftName = playlist?.name ?? ""
                        isRenaming = true
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("Rename playlist", isPresented: $isRenaming) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let playlist { library.rename(playlist, to: draftName) }
            }
        }
    }
}

/// Routes for the two built-in library screens.
struct LibraryRouteDestination: View {
    let route: LibraryRoute

    var body: some View {
        switch route {
        case .liked: LikedSongsScreen()
        case .recent: RecentScreen()
        }
    }
}
