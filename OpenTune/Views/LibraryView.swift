import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerEngine
    @State private var isCreatingPlaylist = false
    @State private var newPlaylistName = ""
    @State private var isImporting = false
    @State private var importError: String?

    var body: some View {
        List {
            Section {
                NavigationLink(value: LibraryRoute.liked) {
                    LibraryRow(symbol: "heart.fill",
                               color: .pink,
                               title: "Me gusta",
                               detail: "\(library.likedSongs.count) canciones")
                }
                NavigationLink(value: LibraryRoute.recent) {
                    LibraryRow(symbol: "clock.fill",
                               color: .orange,
                               title: "Reproducidas",
                               detail: "\(library.recent.count) canciones")
                }
                NavigationLink(value: LibraryRoute.local) {
                    LibraryRow(symbol: "folder.fill",
                               color: .teal,
                               title: "Archivos locales",
                               detail: "\(library.localSongs.count) canciones")
                }
            }

            Section {
                if library.playlists.isEmpty {
                    Text("Todavía no hay listas. Toca + para crear una.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(library.playlists) { playlist in
                        NavigationLink(value: PlaylistRoute(id: playlist.id)) {
                            LibraryRow(symbol: "music.note.list",
                                       color: app.settings.accent,
                                       title: playlist.name,
                                       detail: "\(playlist.songs.count) canciones")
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
                Text("Listas")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Biblioteca")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        newPlaylistName = ""
                        isCreatingPlaylist = true
                    } label: {
                        Label("Nueva lista", systemImage: "music.note.list")
                    }
                    Button {
                        isImporting = true
                    } label: {
                        Label("Importar archivo de audio", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Añadir")
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                Task {
                    if await library.importAudio(from: url) == nil {
                        importError = "No se pudo copiar ese archivo a la app."
                    }
                }
            case let .failure(error):
                importError = error.localizedDescription
            }
        }
        .alert("Nueva lista", isPresented: $isCreatingPlaylist) {
            TextField("Nombre", text: $newPlaylistName)
            Button("Cancelar", role: .cancel) {}
            Button("Crear") {
                _ = library.createPlaylist(named: newPlaylistName)
            }
        }
        .overlay(alignment: .top) {
            if let importError {
                Text(importError)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.92), in: Capsule())
                    .padding(.top, 8)
                    .onTapGesture { self.importError = nil }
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
    case local
}

struct LikedSongsScreen: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine

    var body: some View {
        ScrollView {
            if library.likedSongs.isEmpty {
                EmptyState(symbol: "heart",
                           title: "Aún no hay canciones que te gusten",
                           message: "Toca el corazón de una canción y aparecerá aquí.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(library.likedSongs) { song in
                        SongRow(song: song, context: library.likedSongs)
                    }
                }
                .padding(.top, 8)
            }
        }
        .navigationTitle("Me gusta")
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
                EmptyState(symbol: "clock", title: "Todavía no has reproducido nada")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(library.recent) { song in
                        SongRow(song: song, context: library.recent)
                    }
                }
                .padding(.top, 8)
            }
        }
        .navigationTitle("Reproducidas")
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
                               title: "Esta lista está vacía",
                               message: "Añade canciones desde el menú ••• de cada pista.")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(playlist.songs) { song in
                            SongRow(song: song, context: playlist.songs)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        library.remove(song, from: playlist)
                                    } label: {
                                        Label("Quitar de la lista", systemImage: "minus.circle")
                                    }
                                }
                        }
                    }
                    .padding(.top, 8)
                }
            } else {
                EmptyState(symbol: "questionmark.circle", title: "Lista no encontrada")
            }
        }
        .navigationTitle(playlist?.name ?? "Lista")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        guard let playlist, !playlist.songs.isEmpty else { return }
                        player.playSongs(playlist.songs)
                    } label: {
                        Label("Reproducir", systemImage: "play.fill")
                    }
                    Button {
                        draftName = playlist?.name ?? ""
                        isRenaming = true
                    } label: {
                        Label("Renombrar", systemImage: "pencil")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("Renombrar lista", isPresented: $isRenaming) {
            TextField("Nombre", text: $draftName)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") {
                if let playlist { library.rename(playlist, to: draftName) }
            }
        }
    }
}

struct LocalFilesScreen: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine
    @State private var isImporting = false
    @State private var importError: String?

    var body: some View {
        ScrollView {
            if library.localSongs.isEmpty {
                EmptyState(symbol: "folder",
                           title: "No hay audio importado",
                           message: "Usa el botón + de Biblioteca para copiar un archivo de audio a la app. Se reproduce sin conexión, sin YouTube.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(library.localSongs) { song in
                        SongRow(song: song, context: library.localSongs)
                            .contextMenu {
                                Button(role: .destructive) {
                                    library.removeLocal(song)
                                } label: {
                                    Label("Eliminar archivo", systemImage: "trash")
                                }
                            }
                    }
                }
                .padding(.top, 8)
            }
        }
        .navigationTitle("Archivos locales")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 16) {
                    Button {
                        isImporting = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .accessibilityLabel("Importar archivo de audio")

                    Button {
                        guard !library.localSongs.isEmpty else { return }
                        player.playSongs(library.localSongs)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .disabled(library.localSongs.isEmpty)
                }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                Task {
                    if await library.importAudio(from: url) == nil {
                        importError = "No se pudo copiar ese archivo a la app."
                    }
                }
            case let .failure(error):
                importError = error.localizedDescription
            }
        }
        .alert("Error al importar", isPresented: Binding(get: { importError != nil },
                                                    set: { if !$0 { importError = nil } })) {
            Button("Vale", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }
}

/// Routes for the built-in library screens.
struct LibraryRouteDestination: View {
    let route: LibraryRoute

    var body: some View {
        switch route {
        case .liked: LikedSongsScreen()
        case .recent: RecentScreen()
        case .local: LocalFilesScreen()
        }
    }
}
