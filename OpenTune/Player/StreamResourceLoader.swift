import AVFoundation
import Foundation

/// Serves the signed YouTube media URL to `AVPlayer` range by range.
///
/// Handing the URL straight to `AVPlayer` leaves the transfer to Apple's client,
/// and that client does three things badly with `googlevideo`:
///
/// 1. It fetches as `AppleCoreMedia`, not as the InnerTube client the URL was
///    signed for, so the header has to be forced through an undocumented key.
/// 2. It fetches the header, reports `readyToPlay` with the right duration, and
///    then stalls: the clock never leaves zero and nothing is logged.
/// 3. It retries ranges its own way, which is not what the CDN expects.
///
/// Giving the asset a scheme `AVPlayer` cannot fetch sends every request here
/// instead. `URLSession` is the client that already answers `206` to these URLs,
/// so each range the player asks for is fetched there and handed back as it
/// arrives. Playback stays progressive: the player asks while it plays, nothing
/// is downloaded first, and memory stays at one chunk.
final class StreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let shared = StreamResourceLoader()

    private static let scheme = "opentune-stream"
    /// `contentInformationRequest` wants a uniform type identifier, not the
    /// `audio/mp4` MIME type YouTube sends.
    private static let audioUTI = "public.mpeg-4-audio"
    private static let chunk = 16 * 1024

    private let queue = DispatchQueue(label: "com.opentune.stream-loader")
    private let lock = NSLock()
    private var sources: [String: PlaybackSource] = [:]
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var requestCount = 0
    private var bytesServed = 0
    private var lastProblem: String?

    /// What the loader did for the current track, for the error message and the
    /// diagnostics screen: how many ranges were asked for, how much was handed
    /// over, and what broke.
    func report() -> String {
        lock.lock()
        defer { lock.unlock() }
        var parts = ["\(requestCount) range request(s), \(bytesServed / 1024) KB served"]
        if let lastProblem {
            parts.append("last problem: \(lastProblem)")
        }
        return parts.joined(separator: " · ")
    }

    /// An asset the player can stream. Imported files stay files: they need no
    /// help, and `AVPlayer` reads them natively.
    func asset(for source: PlaybackSource) -> AVURLAsset {
        guard !source.url.isFileURL else { return AVURLAsset(url: source.url) }
        let id = UUID().uuidString.lowercased()
        lock.lock()
        sources[id] = source
        requestCount = 0
        bytesServed = 0
        lastProblem = nil
        lock.unlock()
        guard let proxy = URL(string: "\(Self.scheme)://track/\(id)") else {
            return AVURLAsset(url: source.url)
        }
        let asset = AVURLAsset(url: proxy)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let source = source(for: loadingRequest.request.url) else { return false }
        let key = ObjectIdentifier(loadingRequest)
        let task = Task { [weak self] in
            await self?.serve(loadingRequest, source: source)
            self?.finished(key)
        }
        lock.lock()
        running[key] = task
        lock.unlock()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        lock.lock()
        let task = running.removeValue(forKey: key)
        lock.unlock()
        task?.cancel()
    }

    // MARK: - Serving one range

    private func serve(_ request: AVAssetResourceLoadingRequest, source: PlaybackSource) async {
        let ask = request.dataRequest
        let start = Int64(ask?.requestedOffset ?? 0)
        let length = ask?.requestedLength ?? 0
        let wantsEverything = ask?.requestsAllDataToEndOfResource ?? true
        noteRequested()

        // The player asks for the last bytes it has plus more while it plays, so
        // forwarding its own range is what keeps this a stream and not a copy.
        var range = "bytes=\(start)-"
        if !wantsEverything, length > 0 {
            range = "bytes=\(start)-\(start + Int64(length) - 1)"
        }

        var upstream = URLRequest(url: source.url)
        upstream.timeoutInterval = 30
        upstream.setValue(range, forHTTPHeaderField: "Range")
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in source.headers where key.lowercased() != "range" {
            upstream.setValue(value, forHTTPHeaderField: key)
        }

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: upstream)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            guard (200..<300).contains(http.statusCode) else {
                noteProblem("HTTP \(http.statusCode) from the media host")
                throw URLError(.badServerResponse)
            }
            if let info = request.contentInformationRequest {
                info.contentType = Self.audioUTI
                info.isByteRangeAccessSupported = true
                if let total = Self.totalLength(of: http) {
                    info.contentLength = total
                }
            }
            guard let data = ask else {
                // A metadata-only request: the length above is all it wanted.
                request.finishLoading()
                return
            }

            var buffer = Data()
            buffer.reserveCapacity(Self.chunk * 2)
            // `googlevideo` honours `Range`, but a CDN or a proxy in front of it
            // may not: if the answer is the whole file, the bytes before the
            // requested offset still have to be skipped, never handed over.
            var skip = http.statusCode == 200 ? start : 0
            var remaining = (!wantsEverything && length > 0) ? Int64(length) : Int64.max
            for try await byte in bytes {
                if Task.isCancelled { return }
                if skip > 0 {
                    skip -= 1
                    continue
                }
                if remaining <= 0 { break }
                buffer.append(byte)
                remaining -= 1
                if buffer.count >= Self.chunk {
                    noteServed(buffer.count)
                    data.respond(with: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty {
                noteServed(buffer.count)
                data.respond(with: buffer)
            }
            request.finishLoading()
        } catch {
            // A cancelled request is not an error: the player moved on.
            if Task.isCancelled { return }
            noteProblem(error.localizedDescription)
            request.finishLoading(with: error)
        }
    }

    private func noteRequested() {
        lock.lock()
        requestCount += 1
        lock.unlock()
    }

    private func noteServed(_ count: Int) {
        lock.lock()
        bytesServed += count
        lock.unlock()
    }

    private func noteProblem(_ text: String) {
        lock.lock()
        lastProblem = text
        lock.unlock()
    }

    /// `googlevideo` answers a range with `Content-Range: bytes a-b/total`; the
    /// total is the size the player needs to lay out the track.
    private static func totalLength(of response: HTTPURLResponse) -> Int64? {
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            let text = contentRange[contentRange.index(after: slash)...]
                .trimmingCharacters(in: .whitespaces)
            if let total = Int64(text) { return total }
        }
        let length = response.expectedContentLength
        return length > 0 ? length : nil
    }

    private func source(for url: URL?) -> PlaybackSource? {
        guard let url, url.scheme == Self.scheme else { return nil }
        let id = url.lastPathComponent
        lock.lock()
        defer { lock.unlock() }
        return sources[id]
    }

    private func finished(_ key: ObjectIdentifier) {
        lock.lock()
        running.removeValue(forKey: key)
        lock.unlock()
    }
}
