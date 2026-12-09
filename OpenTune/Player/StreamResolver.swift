import AVFoundation
import Foundation

/// What the player needs to start a track: a URL plus the headers it has to
/// send with it.
struct PlaybackSource {
    var url: URL
    var headers: [String: String]
}

extension AVURLAsset {
    /// An asset that fetches like the InnerTube client that asked for the URL.
    ///
    /// `AVPlayerItem(url:)` requests as `AppleCoreMedia`, which is not what
    /// Google handed the stream to. iOS 16 has an official key for the agent;
    /// the `Referer` still needs the long-standing options key, used by every
    /// media player that talks to a signed URL.
    static func tuned(for source: PlaybackSource) -> AVURLAsset {
        var options: [String: Any] = [:]
        if let userAgent = source.headers["User-Agent"] {
            options[AVURLAssetHTTPUserAgentKey] = userAgent
        }
        var extra = source.headers
        extra.removeValue(forKey: "User-Agent")
        if !extra.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = extra
        }
        guard !options.isEmpty else { return AVURLAsset(url: source.url) }
        return AVURLAsset(url: source.url, options: options)
    }
}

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

    private var cache: [String: (source: PlaybackSource, expires: Date)] = [:]
    private let lifetime: TimeInterval = 20 * 60

    func resolve(_ song: Song, settings: AppSettings) async throws -> PlaybackSource {
        if let local = LibraryStore.localURL(for: song) {
            guard FileManager.default.fileExists(atPath: local.path) else {
                throw InnerTubeError.noAudioStream("The imported file is no longer on this device.")
            }
            return PlaybackSource(url: local, headers: [:])
        }
        if let templated = proxyURL(for: song, template: settings.streamProxy) {
            return PlaybackSource(url: templated, headers: [:])
        }
        if let hit = cache[song.id], hit.expires > Date() {
            return hit.source
        }

        // Google can hand over a URL that this network then refuses (HTTP 403:
        // the signature is tied to the requesting address). Probing it first and
        // moving to the next client beats letting AVPlayer fail with a message
        // that blames the file.
        var lastRefusal = ""
        for _ in 0..<3 {
            let streams = try await InnerTube.shared.audioStreams(videoId: song.id)
            guard let stream = choose(from: streams, quality: settings.quality) else {
                throw InnerTubeError.noAudioStream(
                    "YouTube only offered Opus/WebM audio for this track, which iOS cannot play."
                )
            }
            let headers = streamHeaders(for: stream)
            let status = await probe(stream.url, headers: headers)
            if status == 0 || (200..<300).contains(status) {
                let source = PlaybackSource(url: stream.url, headers: headers)
                cache[song.id] = (source, Date().addingTimeInterval(lifetime))
                return source
            }
            lastRefusal = "HTTP \(status)"
            InnerTube.shared.rotatePlayerClient()
        }
        throw InnerTubeError.noAudioStream(
            "YouTube answered, but the audio URL was refused from this network (\(lastRefusal))."
        )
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

    /// One byte with `Range`, which is what `AVPlayer` starts with. Returns the
    /// HTTP status, or `0` when the request itself failed (no network, DNS).
    private func probe(_ url: URL, headers: [String: String]) async -> Int {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else {
            return 0
        }
        return http.statusCode
    }

    /// Google hands out media URLs tied to the client that asked for them. The
    /// asset has to present the same `User-Agent` and `Referer`; leaving
    /// `AppleCoreMedia` in place is a common reason for a 403 that only shows up
    /// on a device.
    private func streamHeaders(for stream: AudioStream) -> [String: String] {
        var headers: [String: String] = [:]
        if !stream.userAgent.isEmpty {
            headers["User-Agent"] = stream.userAgent
        }
        if !stream.referer.isEmpty {
            headers["Referer"] = stream.referer
            headers["Origin"] = String(stream.referer.dropLast())
        }
        return headers
    }

    private func proxyURL(for song: Song, template: String) -> URL? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filled = trimmed.replacingOccurrences(of: "{id}", with: song.id)
        return URL(string: filled)
    }
}
