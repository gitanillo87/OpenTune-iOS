import Foundation

struct UserPlaylist: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var songs: [Song] = []
    var createdAt: Date = Date()
}

private struct LibrarySnapshot: Codable {
    var liked: [Song] = []
    var playlists: [UserPlaylist] = []
    var recent: [Song] = []
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var likedSongs: [Song] = []
    @Published private(set) var playlists: [UserPlaylist] = []
    @Published private(set) var recent: [Song] = []

    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = base.appendingPathComponent("OpenTune", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("library.json")
        load()
    }

    // MARK: - Liked songs

    func isLiked(_ song: Song) -> Bool {
        likedSongs.contains { $0.id == song.id }
    }

    @discardableResult
    func toggleLike(_ song: Song) -> Bool {
        if let index = likedSongs.firstIndex(where: { $0.id == song.id }) {
            likedSongs.remove(at: index)
            save()
            return false
        }
        likedSongs.insert(song, at: 0)
        save()
        return true
    }

    // MARK: - Playlists

    @discardableResult
    func createPlaylist(named name: String) -> UserPlaylist {
        let playlist = UserPlaylist(name: name.isEmpty ? "New playlist" : name)
        playlists.insert(playlist, at: 0)
        save()
        return playlist
    }

    func delete(_ playlist: UserPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        save()
    }

    func add(_ songs: [Song], to playlist: UserPlaylist) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        let known = Set(playlists[index].songs.map(\.id))
        playlists[index].songs.append(contentsOf: songs.filter { !known.contains($0.id) })
        save()
    }

    func remove(_ song: Song, from playlist: UserPlaylist) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].songs.removeAll { $0.id == song.id }
        save()
    }

    func rename(_ playlist: UserPlaylist, to name: String) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].name = name
        save()
    }

    func playlist(id: UUID) -> UserPlaylist? {
        playlists.first { $0.id == id }
    }

    // MARK: - History

    func notePlayed(_ song: Song) {
        recent.removeAll { $0.id == song.id }
        recent.insert(song, at: 0)
        if recent.count > 100 { recent.removeLast(recent.count - 100) }
        save()
    }

    // MARK: - Storage

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(LibrarySnapshot.self, from: data) else { return }
        likedSongs = snapshot.liked
        playlists = snapshot.playlists
        recent = snapshot.recent
    }

    private func save() {
        let snapshot = LibrarySnapshot(liked: likedSongs, playlists: playlists, recent: recent)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
