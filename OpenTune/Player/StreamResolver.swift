import Foundation

/// What the player needs to start a track: a URL plus the headers it has to
/// send with it, and where it came from.
struct PlaybackSource: Sendable {
    var url: URL
    var headers: [String: String]
    /// Where the URL came from, for the diagnostics screen: `youtube`, an
    /// imported file, a resolver, or `relay <host>`.
    var route: String = ""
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
    /// When both routes have refused, the same answer is repeated for a while
    /// instead of asking again: retrying is what makes the bot check last longer.
    private var refusalUntil: Date?
    private var refusalMessage = ""
    /// What the last relay attempt answered, for the diagnostics screen.
    private(set) var relayReport: [String] = []

    func resolve(_ song: Song, settings: AppSettings) async throws -> PlaybackSource {
        if let local = LibraryStore.localURL(for: song) {
            guard FileManager.default.fileExists(atPath: local.path) else {
                throw InnerTubeError.noAudioStream("El archivo importado ya no está en este dispositivo.")
            }
            return PlaybackSource(url: local, headers: [:], route: "archivo importado")
        }
        if let templated = proxyURL(for: song, template: settings.streamProxy) {
            return PlaybackSource(url: templated, headers: [:], route: "tu resolvedor")
        }
        if let hit = cache[song.id], hit.expires > Date() {
            return hit.source
        }
        if let until = refusalUntil, until > Date() {
            throw InnerTubeError.noAudioStream(refusalMessage)
        }

        // 1. YouTube, with the clients that hand over direct URLs.
        var failure: Error = InnerTubeError.noAudioStream("No se pudo obtener ningún streaming.")
        do {
            let source = try await direct(song, settings: settings)
            refusalUntil = nil
            relayReport = []
            cache[song.id] = (source, Date().addingTimeInterval(lifetime))
            return source
        } catch {
            failure = error
        }

        // 2. The same track asked for by someone else's server. Still streaming:
        // the instance only hands over a media URL, the phone fetches the bytes.
        guard settings.relayEnabled else {
            throw InnerTubeError.noAudioStream(withRelayHint(failure))
        }
        let outcome = await RelayResolver.lookup(videoID: song.id,
                                                 quality: settings.quality,
                                                 custom: settings.relayInstances)
        relayReport = outcome.attempts.map { "\($0.instance): \($0.reason)" }
        if let resolved = outcome.source {
            var source = resolved
            source.route = "relay \(outcome.instance ?? "")"
            refusalUntil = nil
            cache[song.id] = (source, Date().addingTimeInterval(lifetime))
            return source
        }

        refusalMessage = withRelayHint(failure)
        refusalUntil = Date().addingTimeInterval(120)
        throw InnerTubeError.noAudioStream(refusalMessage)
    }

    /// YouTube itself: the player endpoint, one client per try, checking that the
    /// media host is reachable before the URL is handed to the player.
    private func direct(_ song: Song, settings: AppSettings) async throws -> PlaybackSource {
        var lastRefusal = "unknown"
        var lastError: Error?

        for _ in 0..<3 {
            do {
                let streams = try await InnerTube.shared.audioStreams(videoId: song.id)
                guard let stream = choose(from: streams, quality: settings.quality) else {
                    throw InnerTubeError.noAudioStream(
                        "YouTube solo ofreció audio Opus/WebM para esta pista, y iOS no puede reproducirlo."
                    )
                }
                let headers = streamHeaders(for: stream)
                let probe = await reachability(of: stream.url, headers: headers)
                if (200..<300).contains(probe.status) {
                    return PlaybackSource(url: stream.url, headers: headers, route: "youtube")
                }
                lastRefusal = probe.failure ?? "HTTP \(probe.status)"
                lastError = InnerTubeError.noAudioStream(
                    "No se pudo llegar al servidor de audio desde esta red (\(lastRefusal))."
                )
            } catch {
                lastError = error
                // The next client may answer differently, but a bot check is about
                // the address: a different client will not get around it.
                if Self.isBotCheck(error) { throw error }
            }
            InnerTube.shared.rotatePlayerClient()
        }
        throw lastError ?? InnerTubeError.noAudioStream(
            "No se pudo llegar al servidor de audio desde esta red (\(lastRefusal))."
        )
    }

    /// The refusal plus what the relay answered, so the screen says both.
    private func withRelayHint(_ error: Error) -> String {
        var text = error.localizedDescription
        if relayReport.isEmpty {
            text += "\n\nNo se preguntó a ninguna instancia (Ajustes → Relay está desactivado)."
        } else {
            text += "\n\nNinguna instancia pudo reproducirlo tampoco:"
            text += "\n" + relayReport.joined(separator: "\n")
        }
        return text
    }

    func clearCache() {
        cache.removeAll()
        // A retry after changing network must be allowed to ask again.
        refusalUntil = nil
    }

    // MARK: - Downloading

    /// Fetches the whole track into the caches folder and returns the file.
    ///
    /// Not used for playback: the player streams through `StreamResourceLoader`.
    /// It is the control experiment of the diagnostics screen — if a file on
    /// disk plays and the stream does not, the container and the codec are fine
    /// and the transfer is what fails. Files are reused for twenty minutes, the
    /// same as the URLs.
    func download(_ source: PlaybackSource, songID: String) async throws -> URL {
        let directory = try streamsDirectory()
        let target = directory.appendingPathComponent("\(safeName(songID)).m4a")
        if let size = fileSize(at: target),
           let modified = try? FileManager.default.attributesOfItem(atPath: target.path)[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < lifetime, size > 64 * 1024 {
            return target
        }

        var request = URLRequest(url: source.url)
        request.timeoutInterval = 90
        for (key, value) in source.headers { request.setValue(value, forHTTPHeaderField: key) }

        let (temporary, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw InnerTubeError.noAudioStream("El servidor de audio rechazó la descarga (HTTP \(http.statusCode)).")
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }

    private func streamsDirectory() throws -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("Streams", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private func fileSize(at url: URL) -> Int? {
        guard let number = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
            return nil
        }
        return number.intValue
    }

    /// Video ids are safe as file names, but a proxy id may not be.
    private func safeName(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.isEmpty ? "track" : cleaned
    }

    /// "Sign in to confirm you're not a bot" is a check on the address, not on
    /// the track, and no client gets around it.
    private static func isBotCheck(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        return text.contains("not a bot") || text.contains("sign in to confirm")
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

    /// One byte with `Range`, which is what the player starts with.
    private struct Reachability {
        /// HTTP status, or `0` when the request itself never completed.
        var status: Int
        /// Why it failed, in words, so the phone can show it.
        var failure: String?
    }

    private func reachability(of url: URL, headers: [String: String]) async -> Reachability {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return Reachability(status: 0, failure: "the answer was not HTTP")
            }
            return Reachability(status: http.statusCode, failure: nil)
        } catch {
            // `status 0` used to be read as "fine", which hid a network that
            // cannot reach the media host at all: the app then handed the player
            // a URL nobody could fetch and blamed the file.
            return Reachability(status: 0, failure: error.localizedDescription)
        }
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
