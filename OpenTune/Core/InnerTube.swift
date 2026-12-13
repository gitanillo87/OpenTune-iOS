import Foundation
import CryptoKit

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
        case let .http(code): return "El servidor respondió con HTTP \(code)."
        case .malformedData: return "El servidor envió una respuesta que la app no pudo leer."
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
    /// Which player client the next `audioStreams` call starts with.
    private var playerClientOffset = 0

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

    // MARK: - Lyrics

    /// The lyrics YouTube Music shows for a track, or `nil` when it has none.
    ///
    /// The `next` reply points at a browse id for the lyrics page, and browsing
    /// that id returns the text inside a description shelf. That shape has
    /// changed more than once, so every `description` in the reply is a
    /// candidate and the longest one wins.
    func lyrics(videoId: String) async throws -> String? {
        let payload: [String: Any] = ["videoId": videoId, "isAudioOnly": true]
        let next = try await post("next", body: payload)
        guard let browseId = Self.lyricsBrowseId(in: next) else { return nil }
        let page = try await post("browse", body: ["browseId": browseId])
        return Self.bestLyrics(in: page)
    }

    /// Finds the lyrics browse endpoint in a `next` response. Newer responses
    /// expose it as the lyrics tab (`MPLY...`, page type TRACK_LYRICS); older
    /// ones put a `lyrics` key at the top level.
    private static func lyricsBrowseId(in json: JSONValue) -> String? {
        if let direct = json["lyrics"]?["browseId"]?.stringValue, !direct.isEmpty {
            return direct
        }
        for endpoint in json.findAll("browseEndpoint") {
            guard let id = endpoint["browseId"]?.stringValue, id.hasPrefix("MPLY") else { continue }
            return id
        }
        return nil
    }

    private static func bestLyrics(in json: JSONValue) -> String? {
        var candidates: [String] = []
        for node in json.findAll("description") {
            if let text = node.runsText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                candidates.append(text)
            }
        }
        for shelf in json.findAll("musicDescriptionShelfRenderer") {
            guard let raw = shelf["description"]?.runsText else { continue }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { candidates.append(text) }
        }
        return candidates.max { $0.count < $1.count }
    }

    /// Fallback lyrics from LRCLIB (open, no key). Used when YouTube Music has
    /// no lyrics page for the track.
    func lyricsFromLRCLIB(title: String, artist: String, duration: Int?) async throws -> String? {
        let cleanArtist = artist.split(separator: ",").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? artist
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "artist_name", value: cleanArtist),
            URLQueryItem(name: "track_name", value: title),
        ]
        if let duration { items.append(URLQueryItem(name: "duration", value: String(duration))) }
        components?.queryItems = items
        if let url = components?.url, let text = try await Self.fetchLRCLIBLyrics(url: url) {
            return text
        }

        var search = URLComponents(string: "https://lrclib.net/api/search")
        search?.queryItems = [
            URLQueryItem(name: "artist_name", value: cleanArtist),
            URLQueryItem(name: "track_name", value: title),
        ]
        guard let searchURL = search?.url else { return nil }
        var request = URLRequest(url: searchURL)
        request.timeoutInterval = 15
        request.setValue("Mierdify/0.1 (https://github.com/gitanillo87/OpenTune-iOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let json = try JSONValue.decode(data)
        guard let results = json.arrayValue else { return nil }
        for item in results {
            if let plain = item["plainLyrics"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !plain.isEmpty {
                return plain
            }
            if let synced = item["syncedLyrics"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !synced.isEmpty {
                return Self.stripLRC(synced)
            }
        }
        return nil
    }

    private static func fetchLRCLIBLyrics(url: URL) async throws -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Mierdify/0.1 (https://github.com/gitanillo87/OpenTune-iOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let json = try JSONValue.decode(data)
        if let plain = json["plainLyrics"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            return plain
        }
        if let synced = json["syncedLyrics"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !synced.isEmpty {
            return stripLRC(synced)
        }
        return nil
    }

    private static func stripLRC(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let s = String(line)
            guard let close = s.firstIndex(of: "]"), s.first == "[" else { return s }
            let tag = s[s.index(after: s.startIndex)..<close]
            if tag.first?.isNumber == true {
                return String(s[s.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            return s
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Streams

    /// One InnerTube client that can be asked for playable audio.
    ///
    /// YouTube answers in three ways: a direct `url` (playable), a
    /// `signatureCipher` (needs the player's JavaScript to decipher, so no use
    /// here), or a refusal such as `LOGIN_REQUIRED`. The clients below return
    /// direct URLs anonymously, measured in December 2026: 30 formats for
    /// `ANDROID`, 27 for `IOS` and `ANDROID_VR`, including AAC (`itag` 140) with
    /// no `n` throttling parameter. `WEB_REMIX`, `IOS_MUSIC` and `ANDROID_MUSIC`
    /// instead answer `LOGIN_REQUIRED` ("Please sign in") without cookies, so
    /// they are only tried when the person pasted cookies in Settings.
    private struct PlayerClient {
        let name: String
        let number: String
        let version: String
        let userAgent: String
        let host: String
        let context: [String: Any]
        var sendsCookies = false
    }

    private static let playerClients: [PlayerClient] = [
        PlayerClient(
            name: "IOS",
            number: "5",
            version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            host: "www.youtube.com",
            context: [
                "clientName": "IOS",
                "clientVersion": "20.10.4",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.3.2.22D82",
            ]
        ),
        PlayerClient(
            name: "ANDROID",
            number: "3",
            version: "20.10.38",
            userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip",
            host: "www.youtube.com",
            context: [
                "clientName": "ANDROID",
                "clientVersion": "20.10.38",
                "androidSdkVersion": 34,
                "osName": "Android",
                "osVersion": "14",
            ]
        ),
        PlayerClient(
            name: "ANDROID_VR",
            number: "28",
            version: "1.62.27",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            host: "www.youtube.com",
            context: [
                "clientName": "ANDROID_VR",
                "clientVersion": "1.62.27",
                "androidSdkVersion": 32,
                "osName": "Android",
                "osVersion": "12L",
                "deviceMake": "Oculus",
                "deviceModel": "Quest 3",
            ]
        ),
        PlayerClient(
            name: "IOS_MUSIC",
            number: "26",
            version: "7.31.2",
            userAgent: "com.google.ios.youtubemusic/7.31.2 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            host: "music.youtube.com",
            context: [
                "clientName": "IOS_MUSIC",
                "clientVersion": "7.31.2",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.3.2.22D82",
            ],
            sendsCookies: true
        ),
        PlayerClient(
            name: "ANDROID_MUSIC",
            number: "21",
            version: "7.27.52",
            userAgent: "com.google.android.apps.youtube.music/7.27.52 (Linux; U; Android 14) gzip",
            host: "music.youtube.com",
            context: [
                "clientName": "ANDROID_MUSIC",
                "clientVersion": "7.27.52",
                "androidSdkVersion": 34,
                "osName": "Android",
                "osVersion": "14",
            ],
            sendsCookies: true
        ),
        // Last: with a session it is the client the Android app uses, but the web
        // player often answers with ciphered URLs, so it only helps when the
        // mobile clients are refused.
        PlayerClient(
            name: "WEB_REMIX",
            number: "67",
            version: clientVersion,
            userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            host: "music.youtube.com",
            context: [
                "clientName": "WEB_REMIX",
                "clientVersion": clientVersion,
            ],
            sendsCookies: true
        ),
    ]

    /// Asks the player endpoint for playable audio, trying each client until
    /// one hands over direct URLs. Failures are collected so the person sees
    /// what YouTube actually answered instead of a generic error.
    func audioStreams(videoId: String) async throws -> [AudioStream] {
        var refusals: [String] = []

        for step in 0..<Self.playerClients.count {
            let client = Self.playerClients[(step + playerClientOffset) % Self.playerClients.count]
            if client.sendsCookies && config.cookies.isEmpty { continue }
            do {
                let streams = try await playerStreams(videoId: videoId, client: client)
                if !streams.isEmpty { return streams }
                refusals.append("\(client.name): la respuesta no trae audio")
            } catch {
                refusals.append("\(client.name): \(error.localizedDescription)")
            }
        }

        var message = "YouTube no entregó un streaming reproducible para esta pista."
        let botCheck = refusals.contains {
            let text = $0.lowercased()
            return text.contains("not a bot") || text.contains("sign in to confirm")
        }
        if botCheck {
            message = """
            YouTube pide iniciar sesión a esta red ("Sign in to confirm you're not a bot").
            Es una comprobación de tu dirección de internet, no de la pista. Dos salidas: pegar tus cookies de YouTube en Ajustes → Streams, o probar otra red (datos móviles o una VPN). Por sí solo suele desaparecer en unas horas.
            """
            if !config.cookies.isEmpty {
                if Self.sapisidAuthorization(cookies: config.cookies, origin: "https://www.youtube.com") == nil {
                    message += "\nLas cookies que pegaste no tienen SAPISID, así que YouTube no puede ver que son una sesión. Expórtalas de nuevo desde un navegador con la sesión iniciada."
                } else {
                    message += "\nLas cookies se enviaron y YouTube las rechazó igualmente."
                }
            } else if refusals.count > 1 {
                message += "\nTodos los clientes que probó fueron rechazados:"
            }
        }
        if !refusals.isEmpty {
            message += "\n" + refusals.joined(separator: "\n")
        }
        throw InnerTubeError.noAudioStream(message)
    }

    /// Makes the next `audioStreams` call start with a different client, so a
    /// retry is not a second try at the same refused URL.
    func rotatePlayerClient() {
        playerClientOffset = (playerClientOffset + 1) % Self.playerClients.count
    }

    /// `Authorization: SAPISIDHASH <unix>_<sha1("<unix> <SAPISID> <origin>")>`
    ///
    /// Only the web players check this hash: a `Cookie` header alone does not
    /// sign them in. The mobile clients do not use it, and sending it there can
    /// be answered with a 400, so it is added for `music.youtube.com` only.
    static func sapisidAuthorization(cookies: String, origin: String) -> String? {
        var value: String?
        for pair in cookies.split(separator: ";") {
            let text = pair.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("SAPISID=") else { continue }
            value = String(text.dropFirst("SAPISID=".count))
            break
        }
        guard let sapisid = value, !sapisid.isEmpty else { return nil }
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let digest = Insecure.SHA1.hash(data: Data("\(timestamp) \(sapisid) \(origin)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestamp)_\(hex)"
    }

    private func playerStreams(videoId: String, client: PlayerClient) async throws -> [AudioStream] {
        guard let url = URL(string: "https://\(client.host)/youtubei/v1/player?prettyPrint=false") else {
            throw InnerTubeError.malformedData
        }

        var context = client.context
        context["hl"] = config.hl
        context["gl"] = config.gl
        context["timeZone"] = TimeZone.current.identifier
        context["utcOffsetMinutes"] = TimeZone.current.secondsFromGMT() / 60

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(client.number, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://\(client.host)", forHTTPHeaderField: "Origin")
        request.setValue("https://\(client.host)/", forHTTPHeaderField: "Referer")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if !config.cookies.isEmpty {
            request.setValue(config.cookies, forHTTPHeaderField: "Cookie")
            // Only the web player verifies this hash. The mobile clients do not,
            // and some answer a 400 when they see it.
            if client.host == "music.youtube.com",
               let authorization = Self.sapisidAuthorization(cookies: config.cookies,
                                                            origin: "https://\(client.host)") {
                request.setValue(authorization, forHTTPHeaderField: "Authorization")
                request.setValue("https://\(client.host)", forHTTPHeaderField: "X-Origin")
            }
        }

        let playbackContext: [String: Any] = [
            "contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"],
        ]
        let payload: [String: Any] = [
            "context": ["client": context],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": playbackContext,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw InnerTubeError.malformedData }
        guard (200..<300).contains(http.statusCode) else { throw InnerTubeError.http(http.statusCode) }

        let json = try JSONValue.decode(data)

        if let status = json["playabilityStatus"]?["status"]?.stringValue, status != "OK" {
            let reason = json["playabilityStatus"]?["reason"]?.stringValue ?? status
            throw InnerTubeError.noAudioStream(reason)
        }

        return Self.parseStreams(from: json, client: client)
    }

    private static func parseStreams(from json: JSONValue, client: PlayerClient) -> [AudioStream] {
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
                quality: node["audioQuality"]?.stringValue ?? "",
                userAgent: client.userAgent,
                referer: "https://\(client.host)/"
            )
        }
        return streams.sorted { $0.bitrate > $1.bitrate }
    }
}

