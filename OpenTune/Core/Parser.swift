import Foundation

/// Turns InnerTube renderer trees into the small models the UI uses.
///
/// The endpoints are generous but inconsistent: the same logical list arrives
/// as a carousel on the home page, as a shelf on an album page and as bare
/// rows in search results. Everything here is deliberately shape-tolerant.
enum Parser {

    // MARK: - Pages

    static func page(from json: JSONValue, endpoint: String) -> Page {
        var page = Page(endpoint: endpoint)
        page.header = header(from: json)
        page.shelves = shelves(from: json)
        page.continuation = continuationToken(from: json)
        return page
    }

    private static let shelfKeys = [
        "musicCarouselShelfRenderer",
        "musicShelfRenderer",
        "musicPlaylistShelfRenderer",
        "gridRenderer",
    ]

    private static func shelves(from json: JSONValue) -> [Shelf] {
        var shelves: [Shelf] = []

        for (key, node) in orderedNodes(matching: shelfKeys, in: json) {
            var items: [MediaRef] = []
            let contents = node["contents"]?.arrayValue
                ?? node["items"]?.arrayValue
                ?? []

            for content in contents {
                guard let ref = ref(from: content) else { continue }
                if !items.contains(where: { $0.identity == ref.identity }) {
                    items.append(ref)
                }
            }

            guard !items.isEmpty else { continue }

            let title = shelfTitle(node) ?? fallbackTitle(for: key, items: items)
            let style: Shelf.Style = key == "musicCarouselShelfRenderer" || key == "gridRenderer" ? .carousel : .list
            shelves.append(Shelf(title: title, subtitle: nil, items: items, style: style))
        }

        if shelves.isEmpty {
            let rows = json.findAll("musicResponsiveListItemRenderer").compactMap { ref(from: $0) }
            if !rows.isEmpty {
                shelves.append(Shelf(title: "Results", items: dedupe(rows), style: .list))
            }
        }

        return shelves
    }

    private static func fallbackTitle(for key: String, items: [MediaRef]) -> String {
        if key == "gridRenderer" { return "Browse" }
        if items.allSatisfy({ $0.kind == .song }) { return "Songs" }
        return "More"
    }

    private static func shelfTitle(_ node: JSONValue) -> String? {
        let candidates = [
            node["header"]?["musicCarouselShelfBasicHeaderRenderer"]?["title"],
            node["header"]?["musicShelfRendererHeader"]?["title"],
            node["title"],
        ]
        for candidate in candidates {
            if let text = candidate?.runsText, !text.isEmpty { return text }
        }
        return nil
    }

    private static func dedupe(_ items: [MediaRef]) -> [MediaRef] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.identity).inserted }
    }

    private static func continuationToken(from json: JSONValue) -> String? {
        if let token = json.findAll("continuationItemRenderer")
            .first?["continuationEndpoint"]?["continuationCommand"]?["token"]?.stringValue {
            return token
        }
        return json.findAll("nextContinuationData").first?["continuation"]?.stringValue
    }

    /// Walks the tree and returns `(key, node)` pairs in document order, so
    /// shelves keep the order YouTube sent them in.
    private static func orderedNodes(matching keys: [String], in json: JSONValue) -> [(String, JSONValue)] {
        let wanted = Set(keys)
        var found: [(String, JSONValue)] = []

        func walk(_ node: JSONValue) {
            switch node {
            case let .object(dictionary):
                for (key, child) in dictionary {
                    if wanted.contains(key) { found.append((key, child)) }
                    walk(child)
                }
            case let .array(items):
                for item in items { walk(item) }
            default:
                break
            }
        }

        walk(json)
        return found
    }

    // MARK: - Header

    private static func header(from json: JSONValue) -> PageHeader? {
        let keys = [
            "musicResponsiveHeaderRenderer",
            "musicDetailHeaderRenderer",
            "musicImmersiveHeaderRenderer",
            "musicVisualHeaderRenderer",
            "musicEditablePlaylistDetailHeaderRenderer",
        ]

        guard let node = keys.compactMap({ json.firstValue(for: $0) }).first else { return nil }

        let title = node["title"]?.runsText
            ?? node["title"]?["text"]?.stringValue
        guard let title, !title.isEmpty else { return nil }

        let subtitle = node["subtitle"]?.runsText
            ?? node["straplineTextOne"]?.runsText
            ?? node["description"]?.runsText

        let artwork = artworkURL(from: node, keys: ["thumbnail", "foregroundThumbnail", "backgroundImage"])

        return PageHeader(title: title,
                          subtitle: subtitle,
                          artwork: artwork,
                          kind: nil,
                          browseId: node["browseId"]?.stringValue)
    }

    // MARK: - Rows and cards

    static func ref(from container: JSONValue) -> MediaRef? {
        if let row = container["musicResponsiveListItemRenderer"] {
            return refFromResponsiveRow(row)
        }
        if let row = container["musicTwoRowItemRenderer"] {
            return refFromTwoRow(row)
        }
        if container["flexColumns"] != nil {
            return refFromResponsiveRow(container)
        }
        if container["thumbnailRenderer"] != nil {
            return refFromTwoRow(container)
        }
        if let panel = container["playlistPanelVideoRenderer"], let song = song(from: panel) {
            return .song(song)
        }
        return nil
    }

    private static func refFromResponsiveRow(_ row: JSONValue) -> MediaRef? {
        let columns = row["flexColumns"]?.arrayValue ?? []
        let titleText = columns.first?["musicResponsiveListItemFlexColumnRenderer"]?["text"]
        guard let title = titleText?.runsText, !title.isEmpty else { return nil }

        let metadata = columns.count > 1
            ? columns[1]["musicResponsiveListItemFlexColumnRenderer"]?["text"]
            : nil
        let trailing = columns.count > 2
            ? columns[2]["musicResponsiveListItemFlexColumnRenderer"]?["text"]
            : nil

        var artists: [String] = []
        var artistIds: [String] = []
        var album: String?
        var albumId: String?
        var duration: Int?

        for run in metadata?["runs"]?.arrayValue ?? [] {
            let text = run["text"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
            if text.isEmpty { continue }
            if text == "•" || text == "·" { continue }

            let browseId = run["navigationEndpoint"]?["browseEndpoint"]?["browseId"]?.stringValue
            if let browseId, browseId.hasPrefix("UC") {
                artists.append(text)
                artistIds.append(browseId)
                continue
            }
            if let browseId, browseId.hasPrefix("MPRE") {
                album = text
                albumId = browseId
                continue
            }
            if let seconds = parseDuration(text) {
                duration = seconds
                continue
            }
        }

        if artists.isEmpty, let text = metadata?.runsText {
            let first = text.components(separatedBy: "•").first?.trimmingCharacters(in: .whitespaces)
            if let first, !first.isEmpty { artists = [first] }
        }

        let plays = trailing?.runsText

        // Kept in small steps: one long optional chain makes the type checker
        // give up, and a line that ends with `?` starts a new expression.
        let playButton = row["overlay"]?["musicItemThumbnailOverlayRenderer"]?["content"]?["musicPlayButtonRenderer"]
        let watch = playButton?["playNavigationEndpoint"]?["watchEndpoint"]

        let firstTitle = columns.first?["musicResponsiveListItemFlexColumnRenderer"]?["text"]
        let firstRun = firstTitle?["runs"]?.arrayValue?.first
        let videoId = row["playlistItemData"]?["videoId"]?.stringValue
            ?? watch?["videoId"]?.stringValue
            ?? firstRun?["navigationEndpoint"]?["watchEndpoint"]?["videoId"]?.stringValue

        let artwork = artworkURL(from: row, keys: ["thumbnail", "thumbnailRenderer"])

        if let videoId {
            let musicConfig = watch?["watchEndpointMusicSupportedConfigs"]?["watchEndpointMusicConfig"]
            let videoType = musicConfig?["musicVideoType"]?.stringValue
            let isVideo = videoType == "MUSIC_VIDEO_TYPE_OMV"

            let song = Song(id: videoId,
                            title: title,
                            artists: artists,
                            artistIds: artistIds,
                            album: album,
                            albumId: albumId,
                            duration: duration,
                            artwork: artwork,
                            isVideo: isVideo,
                            isExplicit: isExplicit(row),
                            plays: plays)
            return .song(song)
        }

        guard let browseId = browseId(in: row) else { return nil }
        let kind = mediaKind(forBrowseId: browseId)
        return MediaRef(kind: kind,
                        id: browseId,
                        title: title,
                        subtitle: subtitleLine(artists: artists, album: album),
                        artwork: artwork,
                        duration: duration,
                        song: nil)
    }

    private static func refFromTwoRow(_ row: JSONValue) -> MediaRef? {
        guard let title = row["title"]?.runsText, !title.isEmpty else { return nil }
        let subtitle = row["subtitle"]?.runsText
        let artwork = artworkURL(from: row, keys: ["thumbnailRenderer", "thumbnail"])

        if let browseId = row["navigationEndpoint"]?["browseEndpoint"]?["browseId"]?.stringValue {
            let kind = mediaKind(forBrowseId: browseId)
            let song: Song? = kind == .song
                ? Song(id: browseId, title: title,
                       artists: subtitle.map { [$0] } ?? [],
                       artwork: artwork)
                : nil
            return MediaRef(kind: kind, id: browseId, title: title, subtitle: subtitle,
                            artwork: artwork, duration: nil, song: song)
        }

        if let videoId = row["navigationEndpoint"]?["watchEndpoint"]?["videoId"]?.stringValue {
            let song = Song(id: videoId, title: title,
                            artists: subtitle.map { [$0] } ?? [],
                            artwork: artwork)
            return .song(song)
        }

        return nil
    }

    private static func browseId(in row: JSONValue) -> String? {
        if let id = row["navigationEndpoint"]?["browseEndpoint"]?["browseId"]?.stringValue {
            return id
        }
        for column in row["flexColumns"]?.arrayValue ?? [] {
            let runs = column["musicResponsiveListItemFlexColumnRenderer"]?["text"]?["runs"]?.arrayValue ?? []
            for run in runs {
                if let id = run["navigationEndpoint"]?["browseEndpoint"]?["browseId"]?.stringValue {
                    return id
                }
            }
        }
        return nil
    }

    static func mediaKind(forBrowseId browseId: String) -> MediaKind {
        if browseId.hasPrefix("MPRE") { return .album }
        if browseId.hasPrefix("UC") { return .artist }
        if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") || browseId.hasPrefix("RD") { return .playlist }
        if browseId.hasPrefix("FE") { return .playlist }
        return .playlist
    }

    private static func subtitleLine(artists: [String], album: String?) -> String? {
        var parts = artists
        if let album { parts.append(album) }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    // MARK: - Queue panel

    static func song(from panel: JSONValue) -> Song? {
        guard let videoId = panel["videoId"]?.stringValue else { return nil }
        let title = panel["title"]?.runsText ?? panel["title"]?.stringValue ?? ""
        guard !title.isEmpty else { return nil }

        var artists: [String] = []
        var artistIds: [String] = []
        var album: String?
        let byline = panel["longBylineText"]?["runs"]?.arrayValue
            ?? panel["shortBylineText"]?["runs"]?.arrayValue
            ?? []
        for run in byline {
            let text = run["text"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !text.isEmpty, text != "•", text != "·" else { continue }
            guard let id = run["navigationEndpoint"]?["browseEndpoint"]?["browseId"]?.stringValue else { continue }
            if id.hasPrefix("UC") {
                artists.append(text)
                artistIds.append(id)
            } else if id.hasPrefix("MPRE"), album == nil {
                album = text
            }
        }

        let duration = parseDuration(panel["lengthText"]?.stringValue ?? "")

        return Song(id: videoId,
                    title: title,
                    artists: artists,
                    artistIds: artistIds,
                    album: album,
                    duration: duration,
                    artwork: artworkURL(from: panel, keys: ["thumbnail", "thumbnailRenderer"]))
    }

    // MARK: - Helpers

    private static func isExplicit(_ row: JSONValue) -> Bool {
        row.findAll("musicBadgeRenderer").contains { badge in
            (badge["label"]?.stringValue ?? badge["text"]?.runsText ?? "").lowercased().contains("explicit")
        }
    }

    /// Picks the largest thumbnail and asks YouTube for a size that looks good
    /// on a phone.
    static func artworkURL(from node: JSONValue, keys: [String]) -> String? {
        for key in keys {
            guard let renderer = node[key] else { continue }
            let candidates = renderer.findAll("thumbnails")
            for list in candidates {
                if let url = list.arrayValue?.last?["url"]?.stringValue {
                    return resizeArtwork(url)
                }
            }
            if let url = renderer["url"]?.stringValue {
                return resizeArtwork(url)
            }
        }
        return nil
    }

    private static func resizeArtwork(_ url: String) -> String {
        guard url.range(of: "=w[0-9]+-h[0-9]+", options: .regularExpression) != nil else { return url }
        return url.replacingOccurrences(of: "=w[0-9]+-h[0-9]+",
                                        with: "=w544-h544",
                                        options: .regularExpression)
    }

    /// Accepts "3:55" and "1:02:03".
    static func parseDuration(_ text: String) -> Int? {
        let parts = text.split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ Int($0) != nil }) else { return nil }
        let numbers = parts.compactMap(Int.init)
        if numbers.count == 2 { return numbers[0] * 60 + numbers[1] }
        return numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
    }
}
