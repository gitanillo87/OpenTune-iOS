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
            throw InnerTubeError.noAudioStream(
                "YouTube only offered Opus/WebM audio for this track, which iOS cannot play."
            )
        }
        cache[song.id] = (stream.url, Date().addingTimeInterval(lifetime))
        return stream.url
    }

    func clearCache() {
        cache.removeAll()
    }

    /// AVFoundation plays AAC in MP4 reliably and does not decode Opus in WebM,
    /// so the MP4 tracks (itag 140 and 139) are the only candidates.
    private func choose(from streams: [AudioStream], quality: AudioQuality) -> AudioStream? {
        let playable = streams.filter { $0.mimeType.contains("mp4") || $0.mimeType.contains("m4a") }
        guard !playable.isEmpty else { return nil }
        switch quality {
        case .high:
            return playable.max { $0.bitrate < $1.bitrate }
        case .normal:
            // Closest to 128 kbps, which is itag 140 on almost every track.
            return playable.min { abs($0.bitrate - 128_000) < abs($1.bitrate - 128_000) }
        }
    }

    private func proxyURL(for song: Song, template: String) -> URL? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filled = trimmed.replacingOccurrences(of: "{id}", with: song.id)
        return URL(string: filled)
    }
}
