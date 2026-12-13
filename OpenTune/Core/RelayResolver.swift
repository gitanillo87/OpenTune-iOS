import Foundation

/// Asks an Invidious instance for a playable track.
///
/// YouTube's "Sign in to confirm you're not a bot" is aimed at the address that
/// calls the `player` endpoint, and it can follow a person from one network to
/// another. An instance makes that call from its own address and hands back a
/// signed media URL, so the phone still streams from `googlevideo` but the
/// request YouTube refuses is not made by the phone.
///
/// The instances below are small volunteer servers: any of them can be down,
/// rate limited, or unable to reach YouTube. They are tried at the same time and
/// the first playable answer wins, so one working instance is enough.
enum RelayResolver {
    /// Measured with real requests in December 2026, in this order. Every entry
    /// is only a candidate: most public instances are down, blocked, or cannot
    /// reach YouTube, and this one answered with a playable AAC track both
    /// through `googlevideo` and through its own proxy.
    static let builtIn = [
        "https://yt.chocolatemoo53.com",
        "https://inv.nadeko.net",
        "https://invidious.nerdvpn.de",
        "https://yewtu.be",
    ]

    /// How many instances are asked at once. Every one of them is a request that
    /// reveals a video id, so the list stays short.
    private static let parallel = 4

    struct Attempt {
        let instance: String
        let reason: String
    }

    struct Outcome {
        var source: PlaybackSource?
        var instance: String?
        var attempts: [Attempt]
    }

    private enum Fetched: Sendable {
        case source(PlaybackSource)
        case failed(String)
    }

    /// The instances to use: whatever the person pasted first, then the built-in
    /// list without repeats. A pasted value may be `host` or `https://host`.
    static func instances(custom: String) -> [String] {
        var list: [String] = []
        let pasted = custom.split { $0 == "," || $0.isNewline || $0 == " " }
        for raw in pasted {
            let text = normalized(String(raw))
            guard !text.isEmpty, !list.contains(text) else { continue }
            list.append(text)
        }
        for raw in builtIn where !list.contains(normalized(raw)) {
            list.append(raw)
        }
        return list
    }

    static func lookup(videoID: String, quality: AudioQuality, custom: String) async -> Outcome {
        let bases = Array(instances(custom: custom).prefix(parallel * 2))
        guard !bases.isEmpty else { return Outcome(attempts: []) }

        return await withTaskGroup(of: (String, Fetched).self) { group in
            var queue = bases[...]
            var attempts: [Attempt] = []

            for _ in 0..<min(parallel, bases.count) {
                let base = queue.removeFirst()
                group.addTask { (base, await fetch(base: base, videoID: videoID, quality: quality)) }
            }

            for await (base, outcome) in group {
                switch outcome {
                case let .source(source):
                    group.cancelAll()
                    return Outcome(source: source, instance: host(base), attempts: attempts)
                case let .failed(reason):
                    attempts.append(Attempt(instance: host(base), reason: reason))
                }
                if let next = queue.first {
                    queue = queue.dropFirst()
                    group.addTask { (next, await fetch(base: next, videoID: videoID, quality: quality)) }
                }
            }
            return Outcome(attempts: attempts)
        }
    }

    // MARK: - One instance

    private static func fetch(base: String, videoID: String, quality: AudioQuality) async -> Fetched {
        guard let endpoint = URL(string: "\(base)/api/v1/videos/\(videoID)") else {
            return .failed("not a URL")
        }

        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200 else { return .failed("HTTP \(status)") }
            data = body
        } catch {
            return .failed(error.localizedDescription)
        }

        guard let json = try? JSONValue.decode(data) else { return .failed("a reply this app cannot read") }
        if let error = json["error"]?.stringValue { return .failed(error) }
        guard let format = audioFormat(in: json, quality: quality) else {
            return .failed("no AAC audio")
        }

        let headers = ["User-Agent": browserUserAgent, "Referer": "\(base)/"]
        let itag = format["itag"]?.intValue ?? 0

        // The instance may point straight at `googlevideo` or at itself. A direct
        // URL can be refused when it is tied to the address that signed it, which
        // is why the instance's own copy is the second try.
        if let direct = mediaURL(from: format, base: base) {
            if await reachable(direct, headers: headers) {
                return .source(PlaybackSource(url: direct, headers: headers))
            }
        }
        guard itag > 0,
              let proxied = URL(string: "\(base)/latest_version?id=\(videoID)&itag=\(itag)&local=true") else {
            return .failed("la URL del audio fue rechazada")
        }
        if await reachable(proxied, headers: headers) {
            return .source(PlaybackSource(url: proxied, headers: headers))
        }
        return .failed("la URL del audio fue rechazada")
    }

    /// One byte, which is what a player asks for first.
    private static func reachable(_ url: URL, headers: [String: String]) async -> Bool {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    /// AAC in MP4 only: AVFoundation does not decode Opus in WebM.
    private static func audioFormat(in json: JSONValue, quality: AudioQuality) -> JSONValue? {
        let formats = json["adaptiveFormats"]?.arrayValue ?? []
        let playable = formats.filter { node in
            let mime = node["mimeType"]?.stringValue ?? node["type"]?.stringValue ?? ""
            guard mime.hasPrefix("audio/") else { return false }
            return mime.contains("mp4") || mime.contains("m4a")
        }
        guard !playable.isEmpty else { return nil }
        switch quality {
        case .high:
            return playable.max { ($0["bitrate"]?.intValue ?? 0) < ($1["bitrate"]?.intValue ?? 0) }
        case .normal:
            return playable.min {
                abs(($0["bitrate"]?.intValue ?? 0) - 128_000) < abs(($1["bitrate"]?.intValue ?? 0) - 128_000)
            }
        }
    }

    private static func mediaURL(from format: JSONValue, base: String) -> URL? {
        guard let raw = format["url"]?.stringValue, !raw.isEmpty else { return nil }
        if raw.hasPrefix("http") { return URL(string: raw) }
        if raw.hasPrefix("/") { return URL(string: base + raw) }
        return URL(string: raw)
    }

    private static func normalized(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if !text.lowercased().hasPrefix("http") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private static func host(_ base: String) -> String {
        URL(string: base)?.host ?? base
    }

    private static let browserUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
}
