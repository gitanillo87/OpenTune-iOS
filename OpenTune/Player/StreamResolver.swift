import Foundation

/// Resolves a playable URL for a track.
///
/// Playback has three sources, in order:
/// 1. A file imported into the Library (`file://`, no network at all).
/// 2. A personal resolver template from Settings (`https://host/audio/{id}`),
///    for people who run their own stream backend.
/// 3. The InnerTube `player` endpoint, using the cookies in Settings when the
///    user has pasted some.
///
/// URLs from YouTube are short lived, so they are cached for twenty minutes.
@MainActor
final class StreamResolver {
    static let shared = StreamResolver()

    private var cache: [String: (url: URL, expires: Date)] = [:]
    private let lifetime: TimeInterval = 20 * 60

    func resolve(_ song: Song, settings: AppSettings) async throws -> URL {
        if let local = LibraryStore.localURL(for: song) {
            guard FileManager.default.fileExists(atPath: local.path) else {
                throw InnerTubeError.noAudioStream("The imported file is no longer on this device.")
            }
            return local
        }
        if let templated = proxyURL(for: song, template: settings.streamProxy) {
            return templated
        }
        if let hit = cache[song.id], hit.expires > Date() {
            return hit.url
        }

        let streams = try await InnerTube.shared.audioStreams(videoId: song.id)
        guard let stream = choose(from: streams, quality: settings.quality) else {
            throw InnerTubeError.noAudioStream("No playable audio stream came back for this track.")
        }
        cache[song.id] = (stream.url, Date().addingTimeInterval(lifetime))
        return stream.url
    }

    func clearCache() {
        cache.removeAll()
    }

    /// AVPlayer plays AAC in MP4 reliably; Opus in WebM is only partially
    /// supported, so MP4 is preferred whenever YouTube offers both.
    private func choose(from streams: [AudioStream], quality: AudioQuality) -> AudioStream? {
        let mp4 = streams.filter { $0.mimeType.contains("mp4") || $0.mimeType.contains("m4a") }
        let pool = mp4.isEmpty ? streams : mp4
        let sorted = pool.sorted { $0.bitrate > $1.bitrate }
        switch quality {
        case .high: return sorted.first
        case .normal: return sorted.last
        }
    }

    private func proxyURL(for song: Song, template: String) -> URL? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filled = trimmed.replacingOccurrences(of: "{id}", with: song.id)
        return URL(string: filled)
    }
}
