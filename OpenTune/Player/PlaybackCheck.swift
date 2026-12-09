import AVFoundation
import Combine
import Foundation

/// End-to-end check of the streaming path, for a phone with no debugger.
///
/// "It does not play" covers three different failures: the `player` endpoint
/// refusing, the media URL refusing, or AVFoundation refusing the file. This
/// runs all three in order and keeps each answer as plain text, so it can be
/// read on the phone or copied out of it.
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

        // 3. Fetching the first kilobytes, with the headers AVPlayer will send.
        var request = URLRequest(url: source.url)
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        for (key, value) in source.headers { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let type = http?.value(forHTTPHeaderField: "Content-Type") ?? "?"
            add("GET: HTTP \(http?.statusCode ?? -1) · \(data.count) B · \(type)")
        } catch {
            add("GET failed: \(error.localizedDescription)")
        }

        // 4. AVFoundation opening the same thing, which is the step a plain
        // download never reaches.
        let item = AVPlayerItem(asset: AVURLAsset.tuned(for: source))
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

        // 5. Actual playback, to tell "opens" from "plays".
        let probe = AVPlayer(playerItem: item)
        probe.isMuted = true
        probe.play()
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        let time = probe.currentTime().seconds
        let shown = time.isFinite ? String(format: "%.2f", time) : "0.00"
        add("probe: \(shown) s · status \(probe.timeControlStatus.rawValue) · waiting: \(probe.reasonForWaitingToPlay?.rawValue ?? "no")")
        probe.pause()
        if !(time.isFinite && time > 0.1) {
            add("The file opened but never advanced. That is AVFoundation, not YouTube.")
        }
    }

    private func add(_ line: String) {
        lines.append(line)
    }
}
