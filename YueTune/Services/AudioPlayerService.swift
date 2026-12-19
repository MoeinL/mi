import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine

/// Core audio engine: AVPlayer playback, background audio session, remote controls,
/// lock-screen metadata, interruption handling and local state persistence.
final class AudioPlayerService: NSObject, ObservableObject {
    @Published var currentTrack: Track?
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var isSlowBuffering = false
    @Published var playbackError: String?
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var queue: [Track] = []
    @Published var currentIndex: Int = 0
    @Published var shuffleEnabled: Bool = false {
        didSet { defaults.set(shuffleEnabled, forKey: Keys.shuffle) }
    }
    @Published var repeatMode: RepeatMode = .off {
        didSet { defaults.set(repeatMode.rawValue, forKey: Keys.repeatMode) }
    }
    @Published var lyrics: [LyricLine] = []
    @Published var lyricsLoaded = false
    @Published var lyricsLoading = false

    private let player: AVPlayer = {
        let player = AVPlayer()
        // Start playing as soon as the first buffer arrives instead of waiting for a large reserve.
        player.automaticallyWaitsToMinimizeStalling = false
        return player
    }()
    private let defaults = UserDefaults.standard
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var timeControlObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var slowBufferingWorkItem: DispatchWorkItem?
    private var wantsPlayback = false
    private var lyricTask: Task<Void, Never>?
    private var jsResolveTask: Task<Void, Never>?
    private var loadToken = UUID()
    private var artworkTask: Task<Void, Never>?
    private var remoteArtwork: UIImage?
    private var lastPersist: TimeInterval = 0
    private var wasPlayingBeforeInterruption = false

    private enum Keys {
        static let shuffle = "yuetune.player.shuffle"
        static let repeatMode = "yuetune.player.repeat"
        static let queue = "yuetune.player.queue"
        static let index = "yuetune.player.index"
        static let track = "yuetune.player.track"
        static let time = "yuetune.player.time"
    }

    override init() {
        super.init()
        shuffleEnabled = defaults.bool(forKey: Keys.shuffle)
        if let raw = defaults.string(forKey: Keys.repeatMode), let mode = RepeatMode(rawValue: raw) {
            repeatMode = mode
        }
        configureAudioSession()
        configureRemoteCommands()
        addObservers()
        configurePlayerObservers()
        addTimeObserver()
        restoreState()
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        timeControlObservation?.invalidate()
        itemStatusObservation?.invalidate()
        slowBufferingWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Setup

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            // Playback still attempts with the current session configuration.
        }
    }

    private func addObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleItemFailedToPlayToEnd(_:)),
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: nil
        )
    }

    @objc private func handleItemFailedToPlayToEnd(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.failPlayback()
        }
    }

    // MARK: - Buffering & item state

    private func configurePlayerObservers() {
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            DispatchQueue.main.async {
                self?.handleTimeControlStatus(status)
            }
        }
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .playing:
            playbackError = nil
            isPlaying = true
            refreshBufferingState()
        case .waitingToPlayAtSpecifiedRate:
            refreshBufferingState()
        case .paused:
            if !wantsPlayback {
                isPlaying = false
                clearBuffering()
            }
            refreshBufferingState()
        @unknown default:
            refreshBufferingState()
        }
    }

    private func refreshBufferingState() {
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let loadingItem: Bool
        if wantsPlayback, let item = player.currentItem, item.status == .unknown {
            loadingItem = true
        } else {
            loadingItem = false
        }
        let buffering = waiting || loadingItem
        guard isBuffering != buffering else { return }
        isBuffering = buffering
        if buffering {
            beginSlowBufferingWatch()
        } else {
            clearBuffering()
        }
    }

    private func beginSlowBufferingWatch() {
        slowBufferingWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isBuffering else { return }
            self.isSlowBuffering = true
        }
        slowBufferingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    private func clearBuffering() {
        slowBufferingWorkItem?.cancel()
        slowBufferingWorkItem = nil
        if isBuffering { isBuffering = false }
        if isSlowBuffering { isSlowBuffering = false }
    }

    private func attachItemObservation(_ item: AVPlayerItem) {
        itemStatusObservation?.invalidate()
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            DispatchQueue.main.async {
                self?.handleItemStatus(status)
            }
        }
    }

    private func handleItemStatus(_ status: AVPlayerItem.Status) {
        switch status {
        case .readyToPlay:
            if let itemDuration = player.currentItem?.duration.seconds,
               itemDuration.isFinite, itemDuration > 0 {
                duration = itemDuration
            }
            refreshBufferingState()
        case .failed:
            failPlayback()
        case .unknown:
            refreshBufferingState()
        @unknown default:
            refreshBufferingState()
        }
    }

    private func failPlayback(message: String? = nil) {
        playbackError = message ?? "播放失败，请检查网络后重试"
        wantsPlayback = false
        isPlaying = false
        clearBuffering()
        updateNowPlaying()
    }

    /// Surfaces the plugin's exact readable message (login required, no stream, ...).
    private static func readablePluginError(_ error: Error) -> String {
        if let hostError = error as? PluginHostError {
            if hostError.isAuthRequired {
                return "\(hostError.message)\n请到「设置 → 插件详情 → 账号登录」完成登录"
            }
            return hostError.message
        }
        if let local = error as? LocalizedError, let description = local.errorDescription, !description.isEmpty {
            return description
        }
        return "播放失败，请检查网络后重试"
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        if type == .began {
            wasPlayingBeforeInterruption = isPlaying
            pause()
        } else if type == .ended {
            let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            if options.contains(.shouldResume), wasPlayingBeforeInterruption {
                play()
            }
            wasPlayingBeforeInterruption = false
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard let info = notification.userInfo,
              let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
        if reason == .oldDeviceUnavailable {
            pause()
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.play() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.next() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.previous() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            DispatchQueue.main.async { self?.seek(to: positionEvent.positionTime) }
            return .success
        }
    }

    private func addTimeObserver() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let seconds = time.seconds
            if seconds.isFinite {
                self.currentTime = max(0, seconds)
                let now = Date().timeIntervalSince1970
                if now - self.lastPersist > 2 {
                    self.lastPersist = now
                    self.persistState()
                }
            }
            if let itemDuration = self.player.currentItem?.duration.seconds,
               itemDuration.isFinite, itemDuration > 0,
               abs(itemDuration - self.duration) > 0.2 {
                self.duration = itemDuration
            }
        }
    }

    private func setupEndObserver(for item: AVPlayerItem) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.handleTrackEnded()
        }
    }

    // MARK: - Public playback controls

    func play(_ track: Track, in tracks: [Track]? = nil) {
        if let tracks, !tracks.isEmpty {
            queue = tracks
            currentIndex = tracks.firstIndex(where: { $0.id == track.id }) ?? 0
        } else if !queue.contains(where: { $0.id == track.id }) {
            queue = [track]
            currentIndex = 0
        } else {
            currentIndex = queue.firstIndex(where: { $0.id == track.id }) ?? 0
        }
        load(track: track, autoplay: true, startAt: 0)
    }

    func playAll(_ tracks: [Track]) {
        guard let first = tracks.first else { return }
        queue = tracks
        currentIndex = 0
        load(track: first, autoplay: true, startAt: 0)
    }

    func play() {
        guard let track = currentTrack else { return }
        if player.currentItem == nil {
            load(track: track, autoplay: true, startAt: currentTime)
            return
        }
        if player.currentItem?.status == .failed {
            load(track: track, autoplay: true, startAt: 0)
            return
        }
        configureAudioSession()
        playbackError = nil
        wantsPlayback = true
        if let item = player.currentItem, item.status == .unknown {
            isBuffering = true
            beginSlowBufferingWatch()
        }
        player.play()
        isPlaying = true
        updateNowPlaying()
        persistState()
    }

    func pause() {
        wantsPlayback = false
        player.pause()
        isPlaying = false
        clearBuffering()
        updateNowPlaying()
        persistState()
    }

    /// Reloads the current song from the start after a stream failure.
    func retry() {
        guard let track = currentTrack else { return }
        load(track: track, autoplay: true, startAt: 0)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, time)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
        updateNowPlaying()
        persistState()
    }

    func next() {
        guard !queue.isEmpty else { return }
        guard let targetIndex = manualNextIndex() else { return }
        currentIndex = targetIndex
        load(track: queue[targetIndex], autoplay: true, startAt: 0)
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 || queue.count == 1 {
            seek(to: 0)
            return
        }
        let index = currentIndex > 0 ? currentIndex - 1 : queue.count - 1
        currentIndex = index
        load(track: queue[index], autoplay: true, startAt: 0)
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    func playTrack(at index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        load(track: queue[index], autoplay: true, startAt: 0)
    }

    func playNext(_ track: Track) {
        guard currentTrack != nil, !queue.isEmpty else { return }
        let insertAt = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertAt)
        persistState()
    }

    private func manualNextIndex() -> Int? {
        guard !queue.isEmpty else { return nil }
        if shuffleEnabled, queue.count > 1 {
            var candidate = currentIndex
            while candidate == currentIndex {
                candidate = Int.random(in: 0..<queue.count)
            }
            return candidate
        }
        return (currentIndex + 1) % queue.count
    }

    private func handleTrackEnded() {
        guard !queue.isEmpty else {
            wantsPlayback = false
            isPlaying = false
            clearBuffering()
            return
        }
        if repeatMode == .one {
            seek(to: 0)
            play()
            return
        }
        if shuffleEnabled, queue.count > 1 {
            let index = manualNextIndex() ?? 0
            currentIndex = index
            load(track: queue[index], autoplay: true, startAt: 0)
            return
        }
        let nextIndex = currentIndex + 1
        if nextIndex < queue.count {
            currentIndex = nextIndex
            load(track: queue[nextIndex], autoplay: true, startAt: 0)
        } else if repeatMode == .all {
            currentIndex = 0
            load(track: queue[0], autoplay: true, startAt: 0)
        } else {
            wantsPlayback = false
            isPlaying = false
            clearBuffering()
            currentTime = duration
            updateNowPlaying()
            persistState()
        }
    }

    // MARK: - Loading

    private func load(track: Track, autoplay: Bool, startAt: TimeInterval) {
        jsResolveTask?.cancel()
        let token = UUID()
        loadToken = token
        let hasDirectStream = !(track.streamURL ?? "").isEmpty

        if !track.isLocal, let pluginID = track.sourcePluginID, !pluginID.isEmpty {
            currentTrack = track
            currentTime = startAt
            duration = track.duration ?? 0
            resetLyrics()
            isPlaying = false
            playbackError = nil
            wantsPlayback = autoplay
            clearBuffering()
            remoteArtwork = nil
            if autoplay {
                isBuffering = true
                beginSlowBufferingWatch()
            }
            updateNowPlaying()
            loadArtwork(for: track)
            loadLyrics(for: track)
            persistState()

            jsResolveTask = Task { [weak self] in
                var resolvedURL: URL?
                var failureMessage: String?
                do {
                    resolvedURL = try await PluginService.shared.resolveStreamURL(pluginID: pluginID, track: track)
                } catch {
                    failureMessage = AudioPlayerService.readablePluginError(error)
                    resolvedURL = await PluginService.shared.resolveWithResolverPlugins(track: track)
                }
                if Task.isCancelled { return }
                if resolvedURL == nil {
                    resolvedURL = await PluginService.shared.resolveWithResolverPlugins(track: track)
                }
                await MainActor.run {
                    guard let self, self.loadToken == token else { return }
                    if let url = resolvedURL {
                        var playable = track
                        playable.streamURL = url.absoluteString
                        self.startPlayback(track: playable, autoplay: autoplay, startAt: startAt)
                    } else if hasDirectStream {
                        self.startPlayback(track: track, autoplay: autoplay, startAt: startAt)
                    } else {
                        self.player.pause()
                        self.failPlayback(message: failureMessage)
                    }
                }
            }
            return
        }

        if !track.isLocal,
           let activeScript = JSSourceEngine.shared.activeScriptSnapshot(),
           activeScript.isEnabled {
            currentTrack = track
            currentTime = startAt
            duration = track.duration ?? 0
            resetLyrics()
            isPlaying = false
            playbackError = nil
            wantsPlayback = autoplay
            clearBuffering()
            remoteArtwork = nil
            if autoplay {
                isBuffering = true
                beginSlowBufferingWatch()
            }
            updateNowPlaying()
            loadArtwork(for: track)
            loadLyrics(for: track)
            persistState()

            jsResolveTask = Task { [weak self] in
                let outcome = await JSSourceEngine.shared.resolveStreamURL(for: track)
                if Task.isCancelled { return }
                await MainActor.run {
                    guard let self, self.loadToken == token else { return }
                    if let outcome {
                        switch outcome {
                        case .success(let url):
                            var playable = track
                            playable.streamURL = url.absoluteString
                            self.startPlayback(track: playable, autoplay: autoplay, startAt: startAt)
                        case .failure:
                            if hasDirectStream {
                                self.startPlayback(track: track, autoplay: autoplay, startAt: startAt)
                            } else {
                                self.player.pause()
                                self.failPlayback()
                            }
                        }
                    } else if hasDirectStream {
                        self.startPlayback(track: track, autoplay: autoplay, startAt: startAt)
                    } else {
                        self.player.pause()
                        self.failPlayback()
                    }
                }
            }
            return
        }

        // No installed plugin, active JS source, or direct stream: fail honestly
        // instead of falling back to any built-in music source.
        guard let urlString = track.streamURL, !urlString.isEmpty, URL(string: urlString) != nil else {
            currentTrack = track
            currentTime = startAt
            duration = track.duration ?? 0
            resetLyrics()
            wantsPlayback = false
            player.pause()
            clearBuffering()
            loadArtwork(for: track)
            loadLyrics(for: track)
            failPlayback(message: "没有可用的播放来源，请先添加音乐插件")
            return
        }
        startPlayback(track: track, autoplay: autoplay, startAt: startAt)
    }

    private func startPlayback(track: Track, autoplay: Bool, startAt: TimeInterval) {
        guard let urlString = track.streamURL, !urlString.isEmpty, let url = URL(string: urlString) else { return }

        currentTrack = track
        currentTime = startAt
        duration = track.duration ?? 0
        resetLyrics()
        isPlaying = false
        playbackError = nil
        wantsPlayback = autoplay
        clearBuffering()
        remoteArtwork = nil

        let item = AVPlayerItem(url: url)
        if !url.isFileURL {
            item.preferredForwardBufferDuration = 2.0
        }
        player.replaceCurrentItem(with: item)
        attachItemObservation(item)
        setupEndObserver(for: item)

        if startAt > 0 {
            let target = CMTime(seconds: startAt, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        if autoplay {
            configureAudioSession()
            wantsPlayback = true
            isBuffering = true
            isSlowBuffering = false
            beginSlowBufferingWatch()
            player.play()
            isPlaying = true
        }

        updateNowPlaying()
        loadArtwork(for: track)
        loadLyrics(for: track)
        persistState()
    }

    private func loadArtwork(for track: Track) {
        artworkTask?.cancel()
        guard let artworkURL = track.artworkURL, !artworkURL.isEmpty else { return }
        artworkTask = Task { [weak self] in
            let image = await ArtworkLoader.shared.image(for: artworkURL)
            await MainActor.run {
                guard let self, !Task.isCancelled, self.currentTrack?.id == track.id else { return }
                self.remoteArtwork = image
                self.updateNowPlaying()
            }
        }
    }

    /// Clears the previous song's lyrics immediately when the track changes so stale
    /// lines never remain on screen while the new song's lyrics are fetched.
    private func resetLyrics() {
        lyricTask?.cancel()
        lyrics = []
        lyricsLoading = false
        lyricsLoaded = false
    }

    private func loadLyrics(for track: Track) {
        lyricTask?.cancel()
        lyrics = []
        lyricsLoaded = false
        let enabled = UserDefaults.standard.object(forKey: LibraryStore.lyricsDefaultsKey) as? Bool ?? true
        guard enabled else {
            lyricsLoading = false
            lyricsLoaded = true
            return
        }
        lyricsLoading = true
        lyricTask = Task { [weak self] in
            var raw: String?
            if let pluginID = track.sourcePluginID, !pluginID.isEmpty {
                raw = await PluginService.shared.fetchLyrics(pluginID: pluginID, track: track)
            }
            if raw == nil {
                raw = await LyricsService.fetchLyrics(for: track)
            }
            let lines = raw.map { LRCParser.parse($0) } ?? []
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.currentTrack?.id == track.id else { return }
                self.lyrics = lines
                self.lyricsLoading = false
                self.lyricsLoaded = true
            }
        }
    }

    func refreshLyricsIfNeeded() {
        guard let track = currentTrack, lyrics.isEmpty, !lyricsLoading else { return }
        let enabled = UserDefaults.standard.object(forKey: LibraryStore.lyricsDefaultsKey) as? Bool ?? true
        guard enabled else { return }
        loadLyrics(for: track)
    }

    // MARK: - Now Playing metadata

    private func updateNowPlaying() {
        var info: [String: Any] = [:]
        if let track = currentTrack {
            info[MPMediaItemPropertyTitle] = track.title
            info[MPMediaItemPropertyArtist] = track.artist
            info[MPMediaItemPropertyAlbumTitle] = track.album
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
            info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        }
        if let image = remoteArtwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info.isEmpty ? nil : info
        if #available(iOS 13.0, *) {
            if currentTrack == nil {
                MPNowPlayingInfoCenter.default().playbackState = .stopped
            } else {
                MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
            }
        }
    }

    // MARK: - Persistence

    private func persistState() {
        if let track = currentTrack, let data = try? JSONEncoder().encode(track) {
            defaults.set(data, forKey: Keys.track)
        } else {
            defaults.removeObject(forKey: Keys.track)
        }
        if let data = try? JSONEncoder().encode(queue) {
            defaults.set(data, forKey: Keys.queue)
        }
        defaults.set(currentIndex, forKey: Keys.index)
        defaults.set(currentTime, forKey: Keys.time)
    }

    private func restoreState() {
        if let data = defaults.data(forKey: Keys.queue),
           let savedQueue = try? JSONDecoder().decode([Track].self, from: data) {
            queue = savedQueue
        }
        if queue.isEmpty {
            currentIndex = 0
        } else {
            currentIndex = min(max(0, defaults.integer(forKey: Keys.index)), queue.count - 1)
        }

        guard let data = defaults.data(forKey: Keys.track),
              let track = try? JSONDecoder().decode(Track.self, from: data),
              let urlString = track.streamURL,
              let url = URL(string: urlString) else { return }
        if track.isLocal, url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            defaults.removeObject(forKey: Keys.track)
            return
        }

        currentTrack = track
        currentTime = max(0, defaults.double(forKey: Keys.time))
        duration = track.duration ?? 0

        let item = AVPlayerItem(url: url)
        if !url.isFileURL {
            item.preferredForwardBufferDuration = 2.0
        }
        player.replaceCurrentItem(with: item)
        attachItemObservation(item)
        setupEndObserver(for: item)
        if currentTime > 0 {
            player.seek(
                to: CMTime(seconds: currentTime, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }
        wantsPlayback = false
        clearBuffering()
        resetLyrics()
        updateNowPlaying()
        loadArtwork(for: track)
        loadLyrics(for: track)
    }
}
