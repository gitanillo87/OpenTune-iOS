import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one

    var symbol: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var isActive: Bool { self != .off }
}

/// Owns the queue, the `AVPlayer` and everything that has to happen when the
/// phone is locked or another app takes the audio route.
@MainActor
final class PlayerEngine: ObservableObject {
    @Published private(set) var queue: [Song] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    /// The player has the item but is not getting audio fast enough. It is
    /// separate from `isBuffering` so a mid-track stall shows the spinner
    /// without the play/pause button changing what it means.
    @Published private(set) var isStalled = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var repeatMode: RepeatMode = .off
    @Published var isShuffleOn = false
    @Published var errorMessage: String?

    private let player = AVPlayer()
    private let settings: SettingsStore
    private let library: LibraryStore

    private var timeObserver: Any?
    private var observers: [NSObjectProtocol] = []
    private var loadTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var radioLoading = false
    private var lastAutomaticTrackId: String?
    private var itemObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var watchdogTask: Task<Void, Never>?
    /// Tracks whose stream URL has already been re-resolved once, so a broken
    /// track fails instead of retrying for ever.
    private var retriedStreams: Set<String> = []
    /// Whether the current item is being fetched by AVPlayer itself, instead of
    /// through `StreamResourceLoader`.
    private var loadedDirectly = false
    private var lastSeekTime: Date?
    /// Only the newest seek may touch the player: an older completion arriving
    /// late must not resume playback where the finger no longer is.
    private var seekGeneration = 0
    /// Where a seek is heading while AVPlayer still reports the old clock. The
    /// UI shows this so the thumb does not jump back mid-seek.
    private var pendingSeekTarget: Double?
    /// After this instant the real clock wins: a target that never arrives must
    /// not pin the bar to a position the audio is not at.
    private var pendingSeekDeadline = Date.distantPast
    private var seekWatchdog: Task<Void, Never>?
    /// Position to start an item at when it has to be rebuilt (a seek the proxy
    /// asset refused), so the track resumes where the finger left it.
    private var pendingResumeTime: Double?

    init(settings: SettingsStore, library: LibraryStore) {
        self.settings = settings
        self.library = library
        // AVPlayer's own rule is to sit and buffer until it is comfortable, and
        // with a signed CDN URL it can decide it is never comfortable: the item
        // is ready, the duration is right, the clock never moves. Off, play()
        // starts as soon as there is audio to play.
        player.automaticallyWaitsToMinimizeStalling = false
        observeTimeControl()
        configureAudioSession()
        registerObservers()
        registerRemoteCommands()
        installTimeObserver()
    }

    // MARK: - Public state

    var current: Song? {
        queue.indices.contains(index) ? queue[index] : nil
    }

    var hasNext: Bool {
        index + 1 < queue.count || repeatMode == .all
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }

    // MARK: - Playing

    func playSong(_ song: Song, context: [Song] = []) {
        let songs = context.isEmpty ? [song] : context
        if let start = songs.firstIndex(where: { $0.id == song.id }) {
            adopt(songs, startingAt: start)
        } else {
            adopt([song], startingAt: 0)
        }
    }

    func playSongs(_ songs: [Song], startAt start: Int = 0) {
        guard !songs.isEmpty else { return }
        adopt(songs, startingAt: min(max(0, start), songs.count - 1))
    }

    /// Plays whatever row was tapped: a song starts a queue, an album or
    /// playlist is opened by the caller, which is what `MediaRef` is for.
    func play(refs: [MediaRef], startingAt ref: MediaRef) {
        let songs = refs.compactMap(\.song)
        guard let song = ref.song ?? songs.first else { return }
        playSong(song, context: songs.isEmpty ? [song] : songs)
    }

    private func adopt(_ songs: [Song], startingAt start: Int) {
        queue = songs
        if isShuffleOn, songs.count > 1 {
            queue = shuffledKeeping(songs, first: songs[start])
            index = 0
        } else {
            index = start
        }
        loadCurrent(autoplay: true)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        guard let song = current else { return }
        if player.currentItem == nil {
            loadCurrent(autoplay: true)
            return
        }
        if player.currentItem?.status == .failed {
            streamFailed(player.currentItem?.error?.localizedDescription)
            return
        }
        activateAudioSession()
        isPlaying = true
        isBuffering = player.currentItem?.status != .readyToPlay
        player.play()
        startWatchdog(for: song)
        updateNowPlaying()
    }

    func pause() {
        watchdogTask?.cancel()
        player.pause()
        isPlaying = false
        isBuffering = false
        isStalled = false
        updateNowPlaying()
    }

    func next(userInitiated: Bool = true) {
        errorMessage = nil
        if index + 1 < queue.count {
            load(index: index + 1, autoplay: true)
        } else if repeatMode == .all {
            load(index: 0, autoplay: true)
        } else if let last = current {
            Task { await extendWithRadio(after: last, thenAdvance: userInitiated) }
        } else {
            isPlaying = false
        }
    }

    func previous() {
        if position > 4 {
            seek(to: 0)
            return
        }
        if index > 0 {
            load(index: index - 1, autoplay: true)
        } else {
            seek(to: 0)
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        guard player.currentItem != nil else {
            position = clamped
            return
        }
        let wasPlaying = isPlaying
        seekGeneration += 1
        let generation = seekGeneration
        seekWatchdog?.cancel()
        lastSeekTime = Date()
        position = clamped
        pendingSeekTarget = clamped
        pendingSeekDeadline = Date().addingTimeInterval(8)
        if wasPlaying {
            isBuffering = true
            isStalled = false
            activateAudioSession()
            player.play()
        }
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        // Exact seek: the loader serves whole ranges, so there is no need to
        // let the player round to a nearby sample.
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, generation == self.seekGeneration else { return }
                guard finished else {
                    // AVPlayer refused to map the time on a proxied asset.
                    // Rebuilding the item at the target always works.
                    self.reload(at: clamped)
                    return
                }
                if wasPlaying, self.isPlaying {
                    self.player.play()
                    self.startSeekWatchdog(target: clamped, generation: generation,
                                           songId: self.current?.id)
                } else {
                    self.pendingSeekTarget = nil
                    self.position = clamped
                }
            }
        }
        updateNowPlaying()
    }

    func seek(toFraction fraction: Double) {
        guard duration > 0 else { return }
        seek(to: fraction * duration)
    }

    /// A finished `seek` only means AVPlayer accepted the request. With the
    /// resource loader in between, the clock can still sit at the old position
    /// while the loader fetches the new range. This waits for the clock to
    /// actually land near the target and, when it never does, rebuilds the item
    /// at the target: a fresh item opened there always plays, which is better
    /// than leaving the song frozen where it was.
    private func startSeekWatchdog(target: Double, generation: Int, songId: String?) {
        seekWatchdog?.cancel()
        seekWatchdog = Task { [weak self] in
            var reached = false
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                guard generation == self.seekGeneration, self.current?.id == songId else { return }
                let now = self.player.currentTime().seconds
                guard now.isFinite else { continue }
                if abs(now - target) < 3 { reached = true }
                if reached {
                    self.pendingSeekTarget = nil
                    self.seekWatchdog = nil
                    if let song = self.current {
                        self.startWatchdog(for: song)
                    }
                    return
                }
            }
            guard let self, generation == self.seekGeneration else { return }
            // The clock never moved. A rebuilt item is the one path that always
            // starts where asked; it is tried once per seek, never in a loop.
            self.reload(at: target)
        }
    }

    /// Rebuilds the current item and starts it at `seconds`.
    private func reload(at seconds: Double) {
        guard current != nil else { return }
        seekWatchdog?.cancel()
        pendingSeekTarget = nil
        pendingResumeTime = seconds
        position = seconds
        load(index: index, autoplay: isPlaying)
    }

    func jump(to newIndex: Int) {
        guard queue.indices.contains(newIndex) else { return }
        load(index: newIndex, autoplay: true)
    }

    // MARK: - Queue editing

    func enqueueNext(_ song: Song) {
        if queue.isEmpty {
            playSong(song)
            return
        }
        let insertAt = min(index + 1, queue.count)
        queue.insert(song, at: insertAt)
    }

    func enqueueLast(_ songs: [Song]) {
        let known = Set(queue.map(\.id))
        queue.append(contentsOf: songs.filter { !known.contains($0.id) })
    }

    func remove(at offsets: IndexSet) {
        let playingId = current?.id
        queue.remove(atOffsets: offsets)
        if queue.isEmpty {
            stop()
            return
        }
        if let playingId, let newIndex = queue.firstIndex(where: { $0.id == playingId }) {
            index = newIndex
        } else {
            index = min(index, queue.count - 1)
            loadCurrent(autoplay: isPlaying)
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        let playingId = current?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let playingId, let newIndex = queue.firstIndex(where: { $0.id == playingId }) {
            index = newIndex
        }
    }

    func toggleShuffle() {
        isShuffleOn.toggle()
        guard let current, queue.count > 1 else { return }
        if isShuffleOn {
            queue = shuffledKeeping(queue, first: current)
            index = 0
        } else if let firstIndex = queue.firstIndex(where: { $0.id == current.id }) {
            index = firstIndex
        }
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    func stop() {
        loadTask?.cancel()
        watchdogTask?.cancel()
        seekWatchdog?.cancel()
        seekGeneration += 1
        pendingSeekTarget = nil
        pendingResumeTime = nil
        itemObservation?.invalidate()
        itemObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        index = 0
        isPlaying = false
        isBuffering = false
        isStalled = false
        position = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Loading

    private func loadCurrent(autoplay: Bool) {
        load(index: index, autoplay: autoplay)
    }

    private func load(index newIndex: Int, autoplay: Bool, direct: Bool = false) {
        guard queue.indices.contains(newIndex) else { return }
        index = newIndex
        let song = queue[newIndex]
        lastSeekTime = nil
        duration = Double(song.duration ?? 0)
        // Taken here, not inside the task: a stale target must never land on a
        // different track if resolving the stream fails for this one.
        let resumeAt = pendingResumeTime
        pendingResumeTime = nil
        pendingSeekTarget = nil
        pendingSeekDeadline = .distantPast
        position = 0
        errorMessage = nil
        if autoplay { isPlaying = true }
        isBuffering = autoplay
        isStalled = false
        lastAutomaticTrackId = nil
        updateNowPlaying()

        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let source = try await StreamResolver.shared.resolve(song, settings: self.settings.settings)
                if Task.isCancelled { return }
                if self.current?.id != song.id { return }

                let item = direct ? self.directItem(from: source) : self.makeItem(from: source)
                self.loadedDirectly = direct
                self.observeItem(item)
                self.player.replaceCurrentItem(with: item)
                // Rebuilt after a seek: open the new item at the target so the
                // song carries on from where the finger was.
                if let resumeAt {
                    self.position = resumeAt
                    // Shown until the new item's clock arrives there; the time
                    // observer gives up on this if it never does.
                    self.pendingSeekTarget = resumeAt
                    self.pendingSeekDeadline = Date().addingTimeInterval(12)
                    // The completion-handler form on purpose: inside a Task the
                    // compiler picks the async `seek` and the call would need an
                    // `await` this path does not want.
                    self.player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600),
                                     toleranceBefore: .zero,
                                     toleranceAfter: .zero,
                                     completionHandler: nil)
                }
                // The spinner stays until the player reports it is playing; the
                // item being installed is not the same as audio coming out.
                // `isPlaying` is the intent: if it was turned off while the
                // stream was being resolved (pause tapped), it stays off.
                if autoplay, self.isPlaying {
                    self.activateAudioSession()
                    self.player.play()
                    self.startWatchdog(for: song)
                }
                self.retriedStreams.remove(song.id)
                self.updateNowPlaying()
                self.library.notePlayed(song)
            } catch {
                if Task.isCancelled { return }
                self.isBuffering = false
                self.isStalled = false
                self.isPlaying = false
                self.errorMessage = error.localizedDescription
                self.updateNowPlaying()
            }
        }
    }

    // MARK: - Recovering a dead stream

    /// Builds the item through the loader, so the bytes are fetched by the
    /// client that already gets a `206` from YouTube instead of by AVPlayer.
    private func makeItem(from source: PlaybackSource) -> AVPlayerItem {
        AVPlayerItem(asset: StreamResourceLoader.shared.asset(for: source))
    }

    /// The other transport: AVPlayer fetches the signed URL itself, with the
    /// headers of the client that asked for it. It is what the app did before the
    /// loader existed, and it is tried when the loader's stream does not start.
    private func directItem(from source: PlaybackSource) -> AVPlayerItem {
        var options: [String: Any] = [:]
        if let userAgent = source.headers["User-Agent"] {
            options[AVURLAssetHTTPUserAgentKey] = userAgent
        }
        var extra = source.headers
        extra.removeValue(forKey: "User-Agent")
        if !extra.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = extra
        }
        guard !options.isEmpty else { return AVPlayerItem(url: source.url) }
        return AVPlayerItem(asset: AVURLAsset(url: source.url, options: options))
    }

    /// A stream that never starts looks exactly like a paused player, and there
    /// is no debugger on the phone. After four seconds at zero it switches to
    /// the other transport; after twelve it says why, with what the loader did.
    private func startWatchdog(for song: Song) {
        watchdogTask?.cancel()
        let startedAt = Date()
        watchdogTask = Task { [weak self] in
            var lastTime: Double = -1
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.current?.id == song.id, self.isPlaying else { return }
                let now = self.player.currentTime().seconds
                let progressing = now.isFinite && now > 0.2 && now > lastTime + 0.1
                if progressing { return }
                lastTime = now.isFinite ? now : lastTime

                // Give a seek a moment: the loader must fetch a new range. The
                // per-seek watchdog above handles a seek that never lands.
                if let seek = self.lastSeekTime, Date().timeIntervalSince(seek) < 6 {
                    continue
                }
                // Initial start: try the other transport once, then wait longer.
                let elapsed = Date().timeIntervalSince(startedAt)
                if elapsed < 9, !self.loadedDirectly, song.localPath == nil {
                    // A rebuilt item starts at zero unless it is told where the
                    // audio had got to.
                    let clock = self.player.currentTime().seconds
                    if clock.isFinite, clock > 1 { self.pendingResumeTime = clock }
                    self.load(index: self.index, autoplay: true, direct: true)
                    return
                }
                if elapsed < 20 { continue }

                let waiting = self.player.reasonForWaitingToPlay?.rawValue ?? "sin motivo indicado"
                let status = self.player.currentItem?.status.rawValue ?? -99
                self.isPlaying = false
                self.isBuffering = false
                self.isStalled = false
                self.errorMessage = self.player.currentItem?.error?.localizedDescription
                    ?? "El audio no llegÃ³ a empezar (estado del Ã­tem \(status), esperando: \(waiting)). Cargador: \(StreamResourceLoader.shared.report()). Si el interruptor de silencio estÃ¡ activado, apÃ¡galo."
                return
            }
        }
    }

    /// Watches the item: an expired or refused stream URL fails here, before any
    /// audio plays, and the end-of-item notification never fires.
    private func observeItem(_ item: AVPlayerItem) {
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let reason = item.error?.localizedDescription
            Task { @MainActor in self?.streamFailed(reason) }
        }
    }

    /// YouTube stream URLs are signed and expire, and the two transports can
    /// fail for different reasons. A failure tries the other transport, then one
    /// silent re-resolve with a different client, then reports.
    private func streamFailed(_ reason: String?) {
        watchdogTask?.cancel()
        guard let song = current, song.localPath == nil else {
            isPlaying = false
            isBuffering = false
            isStalled = false
            errorMessage = reason ?? "La reproducción se detuvo de repente."
            return
        }
        if !loadedDirectly {
            // The loader could not open or feed it. Let the player fetch the URL.
            errorMessage = nil
            isBuffering = true
            load(index: index, autoplay: true, direct: true)
            return
        }
        guard !retriedStreams.contains(song.id) else {
            isPlaying = false
            isBuffering = false
            isStalled = false
            errorMessage = reason ?? "La reproducción se detuvo de repente."
            return
        }
        retriedStreams.insert(song.id)
        StreamResolver.shared.clearCache()
        InnerTube.shared.rotatePlayerClient()
        errorMessage = nil
        isBuffering = true
        load(index: index, autoplay: true)
    }

    // MARK: - Autoplay / radio

    private func extendWithRadio(after song: Song, thenAdvance advance: Bool) async {
        guard settings.settings.autoplayRadio, !radioLoading, lastAutomaticTrackId != song.id else {
            isPlaying = false
            updateNowPlaying()
            return
        }
        radioLoading = true
        lastAutomaticTrackId = song.id
        defer { radioLoading = false }

        do {
            let radioSongs = try await InnerTube.shared.radio(videoId: song.id)
            let known = Set(queue.map(\.id))
            let additions = radioSongs.filter { !known.contains($0.id) }
            guard !additions.isEmpty else {
                isPlaying = false
                return
            }
            let startIndex = queue.count
            queue.append(contentsOf: additions.prefix(30))
            if advance || !isPlaying {
                load(index: startIndex, autoplay: true)
            }
        } catch {
            isPlaying = false
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Playback events

    private func handleTrackEnded() {
        switch repeatMode {
        case .one:
            seek(to: 0)
            player.play()
            isPlaying = true
        case .all:
            load(index: index + 1 < queue.count ? index + 1 : 0, autoplay: true)
        case .off:
            if index + 1 < queue.count {
                load(index: index + 1, autoplay: true)
            } else if let song = current {
                Task { await extendWithRadio(after: song, thenAdvance: true) }
            } else {
                isPlaying = false
            }
        }
    }

    /// `isPlaying` and `isBuffering` used to be set by hand around each call,
    /// so a fallback from one transport to the other cleared and set them in
    /// the same instant: the button showed a spinner, then a pause icon, then a
    /// spinner, which looks like a broken play button. The player's own status
    /// now decides: the button shows the intent (`isPlaying`) and the spinner
    /// is the player waiting for audio.
    private func observeTimeControl() {
        timeControlObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                switch status {
                case .playing:
                    self.isBuffering = false
                    self.isStalled = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isStalled = true
                case .paused:
                    self.isStalled = false
                @unknown default:
                    break
                }
            }
        }
    }

    private func installTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                let seconds = time.seconds
                guard seconds.isFinite else { return }
                // While a seek is in flight AVPlayer keeps reporting the old
                // clock; showing it would make the thumb jump backwards.
                if let target = self.pendingSeekTarget {
                    if abs(seconds - target) > 2.5, Date() < self.pendingSeekDeadline {
                        return
                    }
                    self.pendingSeekTarget = nil
                }
                self.position = max(0, seconds)
                let itemDuration = self.player.currentItem?.duration.seconds ?? 0
                if itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
            }
        }
    }

    // MARK: - Audio session, remote commands, notifications

    /// The category used to be requested with the `.longFormAudio` policy, which
    /// the system refuses on routes that cannot carry it; `try?` swallowed the
    /// error and the app stayed on the default category, where the ring/silent
    /// switch mutes playback. Plain `.playback` ignores that switch.
    private func configureAudioSession() {
        activateAudioSession()
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
        } catch {
            try? session.setCategory(.playback, mode: .default, options: [.duckOthers])
        }
        try? session.setActive(true)
    }

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: positionEvent.positionTime) }
            return .success
        }
    }

    private func registerObservers() {
        let center = NotificationCenter.default

        observers.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            Task { @MainActor in self.handleTrackEnded() }
        })

        observers.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            let reason = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in
                self.streamFailed(reason)
            }
        })

        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in
                if type == .began {
                    self.isPlaying = false
                    self.isBuffering = false
                    self.isStalled = false
                } else if let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                          AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) {
                    self.resume()
                }
            }
        })

        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor in self.pause() }
        })
    }

    // MARK: - Now playing

    private func updateNowPlaying() {
        guard let song = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artistLine,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime().seconds.isFinite
                ? max(0, player.currentTime().seconds) : 0,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : Double(song.duration ?? 0),
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
        ]
        if let album = song.album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let cachedArtwork = artworkCache[song.artwork ?? ""] {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        } else if let urlString = song.artwork {
            loadArtwork(urlString)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(_ urlString: String) {
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let self else { return }
            guard let url = URL(string: urlString),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { return }
            if Task.isCancelled { return }
            guard let current = self.current, current.artwork == urlString else { return }
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.artworkCache[urlString] = artwork
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = artwork
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    // MARK: - Utility

    private func shuffledKeeping(_ songs: [Song], first: Song) -> [Song] {
        var rest = songs.filter { $0.id != first.id }
        rest.shuffle()
        return [first] + rest
    }
}
