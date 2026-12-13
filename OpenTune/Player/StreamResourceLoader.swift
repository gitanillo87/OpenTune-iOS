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
    /// How much of a range is fetched in one go. A `data(for:)` task holds its
    /// window in memory and hands it over when it is complete, so the window is
    /// the latency before the player gets its first bytes: small at the start of
    /// a track, larger once it is playing.
    private static let firstWindow = 64 * 1024
    private static let laterWindow = 256 * 1024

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
        noteRequested()

        // A request with no data request only wants the length and whether
        // ranges work: one byte is enough to answer both.
        guard let ask = request.dataRequest else {
            do {
                let (_, http) = try await fetch(source: source, from: 0, length: 1)
                fill(request.contentInformationRequest, from: http)
                request.finishLoading()
            } catch {
                if Task.isCancelled { return }
                fail(request, with: error)
            }
            return
        }

        let start = Int64(ask.requestedOffset)
        let asked = ask.requestedLength
        let wantsEverything = ask.requestsAllDataToEndOfResource
        // Never answer with more bytes than the request asked for: AVFoundation
        // treats an over-long response as a failed request, which is how a
        // seek used to leave the player with nothing to play.
        //
        // "To the end of the resource" is not taken literally either: the same
        // cap keeps one request from holding the connection for the whole
        // track. The player asks again as it plays.
        let cap: Int64 = 8 << 20
        let remaining: Int64
        if asked > 0 {
            // `min` before the conversion: `requestedLength` can be a sentinel
            // that does not fit in `Int64`.
            remaining = Int64(min(asked, UInt(cap)))
        } else if wantsEverything {
            remaining = cap
        } else {
            remaining = 0
        }
        guard remaining > 0 else {
            request.finishLoading()
            return
        }
        var left = remaining
        var offset = start
        var first = true
        do {
            // The player asks for the last bytes it has plus more while it
            // plays, so its own range is forwarded window by window: playback
            // stays progressive, nothing is downloaded first, and memory stays
            // at one window instead of one response per track. Seek
            // responsiveness comes from cancellation (didCancel stops the task).
            while left > 0 {
                if Task.isCancelled { return }
                let window = first ? Self.firstWindow : Self.laterWindow
                let length = min(left, Int64(window))
                let (data, http) = try await fetch(source: source, from: offset, length: length)
                if first {
                    fill(request.contentInformationRequest, from: http)
                    first = false
                }
                if data.isEmpty { break }

                // `googlevideo` honours `Range`, but a CDN or a proxy in front
                // of it may not: an answer with the whole file has to be
                // trimmed to the offset already served.
                var payload = data
                if http.statusCode == 200, offset > 0 {
                    let skip = Int(offset)
                    guard skip < payload.count else { break }
                    payload = payload.subdata(in: skip..<payload.count)
                }
                if left != Int64.max {
                    payload = Data(payload.prefix(Int(min(left, Int64(payload.count)))))
                }
                if !payload.isEmpty {
                    noteServed(payload.count)
                    ask.respond(with: payload)
                }
                let delivered = Int64(payload.count)
                offset += delivered
                if left != Int64.max { left -= delivered }
                // A 200 means the host sent the whole file, not the window.
                if http.statusCode == 200 { break }
                if delivered == 0 { break }
            }
            request.finishLoading()
        } catch {
            // A cancelled request is not an error: the player moved on.
            if Task.isCancelled { return }
            fail(request, with: error)
        }
    }

    /// One bounded range, in one `data(for:)` task.
    ///
    /// A host that closes the connection before sending the whole range makes
    /// `data(for:)` fail with `NSURLErrorBadServerResponse` (-1011), which is
    /// the error the loader used to report with zero bytes served: the same
    /// range asked for again usually arrives whole, so it is retried once
    /// rather than failing the whole track.
    private func fetch(source: PlaybackSource,
                       from offset: Int64,
                       length: Int64) async throws -> (Data, HTTPURLResponse) {
        let transient: Set<URLError.Code> = [
            .badServerResponse, .networkConnectionLost, .timedOut,
            .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
            .notConnectedToInternet,
        ]
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                return try await fetchOnce(source: source, from: offset, length: length)
            } catch let error as URLError where !Task.isCancelled && transient.contains(error.code) {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    private func fetchOnce(source: PlaybackSource,
                           from offset: Int64,
                           length: Int64) async throws -> (Data, HTTPURLResponse) {
        var upstream = URLRequest(url: source.url)
        upstream.timeoutInterval = 30
        upstream.setValue("bytes=\(offset)-\(offset + max(0, length - 1))", forHTTPHeaderField: "Range")
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in source.headers {
            let name = key.lowercased()
            guard name != "range", name != "accept-encoding" else { continue }
            upstream.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await URLSession.shared.data(for: upstream)
        guard let http = response as? HTTPURLResponse else {
            let message = "the answer was not HTTP"
            noteProblem(message)
            throw InnerTubeError.noAudioStream(message)
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = "HTTP \(http.statusCode) from the media host"
            noteProblem(message)
            throw InnerTubeError.noAudioStream(message)
        }
        return (data, http)
    }

    private func fill(_ info: AVAssetResourceLoadingContentInformationRequest?,
                      from response: HTTPURLResponse) {
        guard let info else { return }
        info.contentType = Self.audioUTI
        info.isByteRangeAccessSupported = true
        if let total = Self.totalLength(of: response) {
            info.contentLength = total
        }
    }

    private func fail(_ request: AVAssetResourceLoadingRequest, with error: Error) {
        if error is CancellationError { return }
        noteProblem(error.localizedDescription)
        request.finishLoading(with: error)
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
