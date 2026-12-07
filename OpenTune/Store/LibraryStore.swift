import AVFoundation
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
    var local: [Song] = []
}

extension LibrarySnapshot {
    /// Decoded field by field so a library written by an older build (or a
    /// Song that gained a property) never fails to load and gets overwritten.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        liked = (try? container.decode([Song].self, forKey: .liked)) ?? []
        playlists = (try? container.decode([UserPlaylist].self, forKey: .playlists)) ?? []
        recent = (try? container.decode([Song].self, forKey: .recent)) ?? []
        local = (try? container.decode([Song].self, forKey: .local)) ?? []
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var likedSongs: [Song] = []
    @Published private(set) var playlists: [UserPlaylist] = []
    @Published private(set) var recent: [Song] = []
    @Published private(set) var localSongs: [Song] = []

    private let folder: URL
    private let fileURL: URL
    private let audioFolder: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        folder = base.appendingPathComponent("OpenTune", isDirectory: true)
        audioFolder = folder.appendingPathComponent("Audio", isDirectory: true)
        fileURL = folder.appendingPathComponent("library.json")
        try? FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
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

    // MARK: - Local files

    /// Copies a file picked in the document browser into the app container so
    /// playback keeps working after the picker goes away.
    func importAudio(from url: URL) async -> Song? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
        let fileName = "audio-\(UUID().uuidString).\(ext)"
        let destination = audioFolder.appendingPathComponent(fileName)

        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            return nil
        }

        let title = url.deletingPathExtension().lastPathComponent
        let song = Song(id: "local-\(UUID().uuidString)",
                        title: title,
                        artists: ["Imported file"],
                        duration: await Self.seconds(of: destination),
                        localPath: "Audio/\(fileName)")
        localSongs.insert(song, at: 0)
        save()
        return song
    }

    func removeLocal(_ song: Song) {
        if let path = song.localPath {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(path))
        }
        localSongs.removeAll { $0.id == song.id }
        likedSongs.removeAll { $0.id == song.id }
        recent.removeAll { $0.id == song.id }
        for index in playlists.indices {
            playlists[index].songs.removeAll { $0.id == song.id }
        }
        save()
    }

    func absoluteURL(for song: Song) -> URL? {
        Self.localURL(for: song)
    }

    static func localURL(for song: Song) -> URL? {
        guard let path = song.localPath else { return nil }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("OpenTune", isDirectory: true).appendingPathComponent(path)
    }

    private static func seconds(of url: URL) async -> Int? {
        let asset = AVURLAsset(url: url)
        guard let time = try? await asset.load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(time)
        return seconds.isFinite && seconds > 0 ? Int(seconds) : nil
    }

    // MARK: - History

    func notePlayed(_ song: Song) {
        guard song.localPath == nil else { return }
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
        localSongs = snapshot.local
    }

    private func save() {
        let snapshot = LibrarySnapshot(liked: likedSongs,
                                       playlists: playlists,
                                       recent: recent,
                                       local: localSongs)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
