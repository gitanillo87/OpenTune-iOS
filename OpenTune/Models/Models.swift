import Foundation

enum MediaKind: String, Codable, Hashable {
    case song
    case album
    case artist
    case playlist
    case episode

    var symbol: String {
        switch self {
        case .song: return "music.note"
        case .album: return "square.stack"
        case .artist: return "person"
        case .playlist: return "music.note.list"
        case .episode: return "waveform"
        }
    }
}

/// A track. `id` is the YouTube video id.
struct Song: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var artists: [String] = []
    var artistIds: [String] = []
    var album: String?
    var albumId: String?
    var duration: Int?
    var artwork: String?
    var isVideo: Bool = false
    var isExplicit: Bool = false
    var plays: String?
    /// Path of an imported file, relative to the app's Application Support
    /// folder. Set for songs added with the local file importer.
    var localPath: String?

    var artistLine: String {
        artists.isEmpty ? "Unknown artist" : artists.joined(separator: ", ")
    }

    var durationText: String {
        guard let duration else { return "--:--" }
        return Self.format(duration)
    }

    static func format(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

/// Anything that can be opened from a shelf or a row.
struct MediaRef: Identifiable, Hashable {
    var kind: MediaKind
    var id: String
    var title: String
    var subtitle: String?
    var artwork: String?
    var duration: Int?
    /// Present for songs, so tapping a row can start playback immediately.
    var song: Song?

    var identity: String { "\(kind.rawValue):\(id)" }

    static func song(_ song: Song) -> MediaRef {
        MediaRef(kind: .song, id: song.id, title: song.title,
                 subtitle: song.artistLine, artwork: song.artwork,
                 duration: song.duration, song: song)
    }
}

struct Shelf: Identifiable {
    enum Style {
        case list
        case carousel
    }

    var id = UUID()
    var title: String
    var subtitle: String?
    var items: [MediaRef]
    var style: Style
}

struct PageHeader {
    var title: String
    var subtitle: String?
    var artwork: String?
    var kind: MediaKind?
    var browseId: String?
}

struct Page {
    var header: PageHeader?
    var shelves: [Shelf] = []
    var continuation: String?
    var endpoint: String
    /// Body sent for the first request, reused for continuation requests.
    var baseBody: [String: Any] = [:]

    init(endpoint: String,
         header: PageHeader? = nil,
         shelves: [Shelf] = [],
         continuation: String? = nil,
         baseBody: [String: Any] = [:]) {
        self.endpoint = endpoint
        self.header = header
        self.shelves = shelves
        self.continuation = continuation
        self.baseBody = baseBody
    }

    var allItems: [MediaRef] { shelves.flatMap(\.items) }
    var isEmpty: Bool { shelves.allSatisfy { $0.items.isEmpty } }
}

enum SearchFilter: String, CaseIterable, Identifiable {
    case all
    case songs
    case albums
    case artists
    case playlists

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Todo"
        case .songs: return "Canciones"
        case .albums: return "Álbumes"
        case .artists: return "Artistas"
        case .playlists: return "Listas"
        }
    }

    /// Base64 protobuf understood by the WEB_REMIX `search` endpoint.
    var params: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoKEAkQBRAKEAMQBA=="
        case .albums: return "EgWKAQIYAWoKEAkQChAFEAMQBA=="
        case .artists: return "EgWKAQIgAWoKEAkQChAFEAMQBA=="
        case .playlists: return "EgeKAQQoAEAB"
        }
    }
}

struct AudioStream: Hashable {
    var itag: Int
    var url: URL
    var mimeType: String
    var bitrate: Int
    var quality: String
    /// Headers of the InnerTube client that produced `url`. The media request
    /// has to look like the one that asked for the stream, and `AVURLAsset`
    /// sends `AppleCoreMedia` on its own unless these are passed along.
    var userAgent: String = ""
    var referer: String = ""
}
