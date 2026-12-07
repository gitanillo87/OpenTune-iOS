import Foundation

struct InnerTubeConfig {
    var hl: String = "en"
    var gl: String = "US"
    /// Optional cookie header for signed-in requests, e.g.
    /// `SAPISID=...; __Secure-3PAPISID=...`. Empty means anonymous.
    var cookies: String = ""
}

enum InnerTubeError: LocalizedError {
    case http(Int)
    case malformedData
    case unavailable(String)
    case noAudioStream(String)

    var errorDescription: String? {
        switch self {
        case let .http(code): return "The server answered with HTTP \(code)."
        case .malformedData: return "The server sent a reply this app could not read."
        case let .unavailable(reason): return reason
        case let .noAudioStream(reason): return reason
        }
    }
}

/// Thin client for the public `music.youtube.com/youtubei` endpoints, mirroring
/// the WEB_REMIX client the Android app talks to.
final class InnerTube {
    static let shared = InnerTube()

    /// Bump when YouTube starts rejecting this version.
    static let clientVersion = "1.20260101.01.00"
    static let clientName = "WEB_REMIX"
    static let clientNumber = "67"

    private let session: URLSession
    private let baseURL = URL(string: "https://music.youtube.com/youtubei/v1/")!
    var config = InnerTubeConfig()

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 60
        configuration.httpAdditionalHeaders = ["Accept-Language": "en"]
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024,
                                          diskCapacity: 32 * 1024 * 1024)
        session = URLSession(configuration: configuration)
    }

    // MARK: - Transport

    private func clientContext() -> [String: Any] {
        [
            "clientName": Self.clientName,
            "clientVersion": Self.clientVersion,
            "hl": config.hl,
            "gl": config.gl,
            "timeZone": TimeZone.current.identifier,
            "utcOffsetMinutes": TimeZone.current.secondsFromGMT() / 60,
        ]
    }

    private func body(merging extras: [String: Any]) -> [String: Any] {
        var payload: [String: Any] = ["context": ["client": clientContext()]]
        for (key, value) in extras { payload[key] = value }
        return payload
    }

    func post(_ endpoint: String, body extras: [String: Any]) async throws -> JSONValue {
        var components = URLComponents(url: baseURL.appendingPathComponent(endpoint),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        guard let url = components?.url else { throw InnerTubeError.malformedData }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.clientNumber, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Self.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        if !config.cookies.isEmpty {
            request.setValue(config.cookies, forHTTPHeaderField: "Cookie")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body(merging: extras))

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw InnerTubeError.malformedData }
        guard (200..<300).contains(http.statusCode) else { throw InnerTubeError.http(http.statusCode) }
        return try JSONValue.decode(data)
    }

    // MARK: - Browse / search

    func home() async throws -> Page {
        try await page(endpoint: "browse", body: ["browseId": "FEmusic_home"])
    }

    func explore() async throws -> Page {
        try await page(endpoint: "browse", body: ["browseId": "FEmusic_explore"])
    }

    func libraryLanding() async throws -> Page {
        try await page(endpoint: "browse", body: ["browseId": "FEmusic_library_landing"])
    }

    func browse(_ browseId: String) async throws -> Page {
        try await page(endpoint: "browse", body: ["browseId": browseId])
    }

    func search(_ query: String, filter: SearchFilter = .all) async throws -> Page {
        var payload: [String: Any] = ["query": query]
        if let params = filter.params { payload["params"] = params }
        return try await page(endpoint: "search", body: payload)
    }

    private func page(endpoint: String, body: [String: Any]) async throws -> Page {
        let json = try await post(endpoint, body: body)
        var page = Parser.page(from: json, endpoint: endpoint)
        page.baseBody = body
        return page
    }

    /// Loads the next tranche of a page (infinite scroll / "show all").
    func nextPage(of page: Page) async throws -> Page {
        guard let token = page.continuation else { return Page(endpoint: page.endpoint, baseBody: page.baseBody) }
        var payload = page.baseBody
        payload["continuation"] = token
        let json = try await post(page.endpoint, body: payload)
        var next = Parser.page(from: json, endpoint: page.endpoint)
        next.baseBody = payload
        return next
    }

    func suggestions(for query: String) async throws -> [String] {
        let json = try await post("music/get_search_suggestions", body: ["input": query])
        return json.findAll("searchSuggestionRenderer").compactMap { node in
            node["suggestion"]?.runsText
        }
    }

    // MARK: - Queue / radio

    /// The "up next" list YouTube Music builds for a video, used for autoplay
    /// and for "start radio".
    func upNext(videoId: String, playlistId: String? = nil) async throws -> [Song] {
        var payload: [String: Any] = ["videoId": videoId, "isAudioOnly": true]
        if let playlistId { payload["playlistId"] = playlistId }
        let json = try await post("next", body: payload)
        return json.findAll("playlistPanelVideoRenderer").compactMap(Parser.song(from:))
    }

    func radio(videoId: String) async throws -> [Song] {
        try await upNext(videoId: videoId, playlistId: "RDAMVM\(videoId)")
    }

    // MARK: - Streams

    /// Asks the player endpoint for playable audio. `client` is the InnerTube
    /// client name; WEB_REMIX is tried first, then the iOS one, which
    /// occasionally has a different answer for signed-in users.
    func audioStreams(videoId: String) async throws -> [AudioStream] {
        var lastReason = "YouTube Music did not return a playable stream for this track."

        for attempt in Self.playerAttempts {
            var request = URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/player?prettyPrint=false")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(attempt.headers["X-YouTube-Client-Name"], forHTTPHeaderField: "X-YouTube-Client-Name")
            request.setValue(attempt.headers["X-YouTube-Client-Version"], forHTTPHeaderField: "X-YouTube-Client-Version")
            request.setValue(attempt.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
            request.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
            if !config.cookies.isEmpty {
                request.setValue(config.cookies, forHTTPHeaderField: "Cookie")
            }
            var client = attempt.context
            client["hl"] = config.hl
            client["gl"] = config.gl
            let payload: [String: Any] = [
                "context": ["client": client],
                "videoId": videoId,
                "contentCheckOk": true,
                "racyCheckOk": true,
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)

            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONValue.decode(data) else {
                continue
            }

            if let status = json["playabilityStatus"]?["status"]?.stringValue, status != "OK" {
                lastReason = json["playabilityStatus"]?["reason"]?.stringValue ?? lastReason
                continue
            }

            let streams = Self.parseStreams(from: json)
            if !streams.isEmpty { return streams }
        }

        throw InnerTubeError.noAudioStream(lastReason)
    }

    private static func parseStreams(from json: JSONValue) -> [AudioStream] {
        let adaptive = json["streamingData"]?["adaptiveFormats"]?.arrayValue ?? []
        let muxed = json["streamingData"]?["formats"]?.arrayValue ?? []
        let candidates = (adaptive + muxed).filter { node in
            (node["mimeType"]?.stringValue ?? "").hasPrefix("audio/")
        }
        let streams: [AudioStream] = candidates.compactMap { node in
            guard let urlString = node["url"]?.stringValue,
                  let url = URL(string: urlString) else { return nil }
            return AudioStream(
                itag: node["itag"]?.intValue ?? 0,
                url: url,
                mimeType: node["mimeType"]?.stringValue ?? "audio/mp4",
                bitrate: node["bitrate"]?.intValue ?? 0,
                quality: node["audioQuality"]?.stringValue ?? ""
            )
        }
        return streams.sorted { $0.bitrate > $1.bitrate }
    }

    private struct PlayerAttempt {
        var headers: [String: String]
        var context: [String: Any]
        var userAgent: String
    }

    private static let playerAttempts: [PlayerAttempt] = [
        PlayerAttempt(
            headers: ["X-YouTube-Client-Name": "67", "X-YouTube-Client-Version": clientVersion],
            context: [
                "clientName": clientName,
                "clientVersion": clientVersion,
            ],
            userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        ),
        PlayerAttempt(
            headers: ["X-YouTube-Client-Name": "26", "X-YouTube-Client-Version": "7.27.0"],
            context: [
                "clientName": "IOS_MUSIC",
                "clientVersion": "7.27.0",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.1.0.22B83",
            ],
            userAgent: "com.google.ios.youtubemusic/7.27.0 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X;)"
        ),
    ]
}
