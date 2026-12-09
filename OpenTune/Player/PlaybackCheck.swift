import AVFoundation
import Combine
import Foundation

/// End-to-end check of the streaming path, for a phone with no debugger.
///
/// "It does not play" covers several different failures: the `player` endpoint
/// refusing, the media URL refusing, `AVPlayer` opening the file and never
/// advancing, and the same file playing from disk. Each one is answered here in
/// plain text, so it can be read on the phone or copied out of it.
@MainActor
final class PlaybackCheck: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var lines: [String] = []

    func run(song: Song?, settings: AppSettings) async {
        guard !running else { return }
        running = true
        lines = []
        defer { running = false }

        let sample = Song(id: "dQw4w9WgXcQ", title: "Never Gonna Give You Up")
        let target = song ?? sample
        add("Track: \(target.title) [\(target.id)]")
        add("Quality: \(settings.quality.label) · cookies: \(settings.cookies.isEmpty ? "none" : "set") · proxy: \(settings.streamProxy.isEmpty ? "none" : "set")")
        if target.localPath != nil {
            add("This track is an imported file; the network steps below use the sample id.")
        }

        // 1. The inner player endpoint, client by client.
        do {
            let streams = try await InnerTube.shared.audioStreams(videoId: sample.id)
            add("player: \(streams.count) audio format(s) for the sample track")
            for stream in streams.prefix(8) {
                add("   itag \(stream.itag) · \(stream.bitrate / 1000) kbps · \(stream.mimeType)")
            }
        } catch {
            add("player refused: \(error.localizedDescription)")
        }

        // 2. What the app itself resolves for the track that was tapped.
        let source: PlaybackSource
        do {
            source = try await StreamResolver.shared.resolve(target, settings: settings)
        } catch {
            add("resolver failed: \(error.localizedDescription)")
            return
        }
        let host = source.url.host ?? source.url.absoluteString
        add("url: \(host)\(source.url.path)")
        if let expire = URLComponents(url: source.url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "expire" })?.value,
           let seconds = Double(expire) {
            add("expires: \(Date(timeIntervalSince1970: seconds).formatted())")
        }

        // 3. Fetching the first kilobytes, with the headers the loader sends.
        var request = URLRequest(url: source.url)
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        for (key, value) in source.headers { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let type = http?.value(forHTTPHeaderField: "Content-Type") ?? "?"
            let range = http?.value(forHTTPHeaderField: "Content-Range") ?? "-"
            add("GET: HTTP \(http?.statusCode ?? -1) · \(data.count) B · \(type) · \(range)")
        } catch {
            add("GET failed: \(error.localizedDescription)")
        }

        // 4. AVFoundation opening it through the loader the app uses.
        let item = AVPlayerItem(asset: StreamResourceLoader.shared.asset(for: source))
        for _ in 0..<24 {
            if item.status == .readyToPlay {
                let seconds = item.duration.seconds
                let shown = seconds.isFinite ? String(format: "%.1f", seconds) : "unknown"
                add("item: ready · duration \(shown) s")
                break
            }
            if item.status == .failed {
                add("item failed: \(item.error?.localizedDescription ?? "no error given")")
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if item.status != .readyToPlay {
            add("item: still status \(item.status.rawValue) after 6 s")
        }

        // 5. Real playback, to tell "opens" from "plays".
        let probe = AVPlayer(playerItem: item)
        probe.isMuted = true
        probe.automaticallyWaitsToMinimizeStalling = false
        probe.play()
        var advanced = false
        for step in 0..<30 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let seconds = probe.currentTime().seconds
            if seconds.isFinite && seconds > 0.2 {
                advanced = true
                add("probe: \(Self.format(seconds)) s of audio in \(Double(step + 1) / 2) s")
                break
            }
            if step == 3 || step == 11 || step == 29 {
                add("probe @\(Double(step + 1) / 2)s: \(Self.describe(probe))")
            }
        }
        probe.pause()

        if !advanced {
            add("The stream opened but never advanced, even at the loader. Checking the same bytes from disk next.")
            await playFromDisk(source, songID: target.id)
        }
    }

    /// The control experiment: the same audio as a file. If this plays, the
    /// bytes are fine and only the transfer is at fault; if it does not, the
    /// problem is the audio itself and nothing about the network matters.
    private func playFromDisk(_ source: PlaybackSource, songID: String) async {
        do {
            let file = try await StreamResolver.shared.download(source, songID: songID)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
            add("download: \(size / 1024) KB at \(file.lastPathComponent)")
            let item = AVPlayerItem(url: file)
            let probe = AVPlayer(playerItem: item)
            probe.isMuted = true
            probe.play()
            for step in 0..<8 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let seconds = probe.currentTime().seconds
                if seconds.isFinite && seconds > 0.2 {
                    add("disk: \(Self.format(seconds)) s of audio in \(Double(step + 1) / 2) s — the audio is fine, the transfer was the problem")
                    probe.pause()
                    return
                }
            }
            add("disk: also stuck at \(Self.format(probe.currentTime().seconds)) s — this is the audio, not the network")
            probe.pause()
        } catch {
            add("download failed: \(error.localizedDescription)")
        }
    }

    private static func describe(_ player: AVPlayer) -> String {
        let status: String
        switch player.timeControlStatus {
        case .paused: status = "paused"
        case .waitingToPlayAtSpecifiedRate: status = "waiting"
        case .playing: status = "playing"
        @unknown default: status = "unknown"
        }
        let waiting = player.reasonForWaitingToPlay?.rawValue ?? "none"
        let item = player.currentItem
        let loaded = item?.loadedTimeRanges.first?.timeRangeValue.duration.seconds ?? 0
        let buffered = loaded.isFinite ? String(format: "%.1f", loaded) : "0"
        let keepUp = item?.isPlaybackLikelyToKeepUp == true ? "yes" : "no"
        let empty = item?.isPlaybackBufferEmpty == true ? "yes" : "no"
        return "\(status) · waiting: \(waiting) · buffered \(buffered)s · keepUp \(keepUp) · empty \(empty)"
    }

    private static func format(_ seconds: Double) -> String {
        seconds.isFinite ? String(format: "%.2f", seconds) : "0.00"
    }

    private func add(_ line: String) {
        lines.append(line)
    }
}
