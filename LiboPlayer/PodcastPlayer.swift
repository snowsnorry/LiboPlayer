import AVFoundation
import MediaPlayer
import Network
import Observation
import UIKit

enum QueueSource: Codable, Hashable {
    case latestEpisodes, saved, downloaded, show(String)
    #if os(iOS)
    case search, home, history, investigation(String)

    static func homeSection(_ section: HomeSection?) -> QueueSource {
        if case .investigation(let id) = section { return .investigation(id) }
        return .home
    }
    #else
    case homeList([Episode])
    #endif
}

#if os(iOS)
enum SleepTimer: Equatable {
    case off
    case interval(minutes: Int, deadline: ContinuousClock.Instant)
    case endOfEpisode

    var expired: Bool {
        guard case let .interval(_, deadline) = self else { return false }
        return ContinuousClock.now >= deadline
    }
}

private struct PlaybackSession: Codable {
    let episode: Episode?
    let queue: PlaybackQueue?
    let needsContinuation: Bool?
    let show: Show?
    let source: QueueSource
    let position, duration: Double
    let speed: Float
}
#endif

@MainActor @Observable
final class PodcastPlayer {
    private let library: PodcastLibrary
    @ObservationIgnored private let engine = AVPlayer()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private var artworkStream: MP3ArtworkStream?
    #endif
    @ObservationIgnored private var audioSessionTask: Task<Void, Error>?
    @ObservationIgnored private var listeningSync: Task<Void, Never>?
    private let studioPlays = StudioPlays()
    private let network = NWPathMonitor()
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?
    @ObservationIgnored private var tick: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failureObserver: NSKeyValueObservation?
    @ObservationIgnored private var transportObserver: NSKeyValueObservation?
    @ObservationIgnored private var playbackRequested = false
    @ObservationIgnored private var audioObservers: [NSObjectProtocol] = []
    private var resumeAfterInterruption = false
    var canPause: Bool { playing || resumeAfterInterruption }
    @ObservationIgnored private var lastSave: Double = 0
    private var publishingProgress = false
    private var nextResumePosition: Double?
    @ObservationIgnored private var pendingSeekPosition: Double?
    private var owner = "guest"
    private(set) var source = QueueSource.latestEpisodes
    private(set) var history = ListeningHistory()
    private(set) var current: Episode?
    private var savedShow: Show?
    var currentShow: Show? { current.flatMap { library.show(for: $0) } ?? savedShow }
    private(set) var playing = false
    private(set) var loading = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    var isAtEnd: Bool { duration > 0 && position >= duration }
    private(set) var speed: Float = 1
    #if os(iOS)
    private(set) var queue = PlaybackQueue()
    private(set) var sleepTimer = SleepTimer.off
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    private var needsLegacyContinuation = false
    var hasPlayer: Bool { current != nil || !queue.manual.isEmpty }
    #endif
    var expanded = false
    var message: String?

    private var libraryOwner: String { library.storageOwner.map { "account." + $0 } ?? "guest" }

    init(library: PodcastLibrary) {
        self.library = library
        owner = libraryOwner
        studioPlays.useAccount(library.account, guestOwner: owner)
        restoreHistory()
        restoreSession()
        network.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied {
                Task { @MainActor in self?.sendPendingPlays() }
            }
        }
        network.start(queue: DispatchQueue(label: "app.liboplayer.plays"))
        transportObserver = engine.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateTransport() }
        }
        tick = engine.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.updateClock() }
        }
        observeAudioSession()
        installCommands()
        library.finalPlayback = { [weak self] in
            guard let self, self.owner == self.libraryOwner,
                  self.playing, self.engine.timeControlStatus == .playing,
                  let episode = self.current, !self.isFinished(episode) else { return nil }
            let seconds = self.pendingSeekPosition ?? self.engine.currentTime().seconds
            guard self.history.shouldSavePosition(seconds, for: episode) else { return nil }
            return LibraryAction(episode: episode.offlineMetadata, playback: .position, seconds: seconds)
        }
        library.leavingOwner = { [weak self] in
            guard let self else { return }
            if self.playing { self.save(publish: true) }
            self.closePlayer()
        }
        library.ownerChanged = { [weak self] in self?.useAccount() }
        library.stopPlayback = { [weak self] in self?.closePlayer() }
        library.progressChanged = { [weak self] entry in self?.applyProgress(entry) }
        for entry in library.entries.values { applyProgress(entry) }
    }

    deinit {
        for observer in audioObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private func observeAudioSession() {
        let session = AVAudioSession.sharedInstance()
        func observe(_ name: Notification.Name, _ handle: @escaping @MainActor (PodcastPlayer, Notification) -> Void) {
            audioObservers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) {
                [weak self] note in
                MainActor.assumeIsolated { if let self { handle(self, note) } }
            })
        }

        #if os(iOS)
        // The output can disappear during a call, while our session is already inactive.
        observe(AVAudioSession.routeChangeNotification) { player, note in
            guard let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            if player.canPause || player.loading || player.playbackRequested { player.pause() }
        }
        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            observe(AVAudioSession.didBecomeInactiveNotification) { player, note in
                guard let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                      context.source == .system else { return }
                player.interrupt(mayResume: context.interruptionContext?.reason == .default)
            }
            observe(AVAudioSession.resumptionRecommendationNotification) { player, note in
                let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
                player.finishInterruption(shouldResume: context?.recommendation == .shouldResume)
            }
            return
        }
        #endif
        #endif
        observe(AVAudioSession.interruptionNotification) { player, note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            if type == AVAudioSession.InterruptionType.began.rawValue {
                #if os(iOS)
                let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
                player.interrupt(mayResume: reason == nil || reason == AVAudioSession.InterruptionReason.default.rawValue)
                #else
                player.pause()
                #endif
            } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                player.finishInterruption(shouldResume: AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume))
            }
        }
    }

    private func interrupt(mayResume: Bool) {
        // AVPlayer can report .paused before the session notification arrives.
        let requested = playbackRequested || loading || resumeAfterInterruption
        pause()
        resumeAfterInterruption = mayResume && requested
    }

    private func finishInterruption(shouldResume: Bool) {
        #if os(iOS)
        checkSleepTimer()
        #endif
        guard resumeAfterInterruption else { return }
        resumeAfterInterruption = false
        if shouldResume { resume() }
    }

    func useAccount() {
        let key = libraryOwner
        guard owner != key else { return }
        #if os(iOS)
        setSleepTimer(.off)
        #endif
        save()
        clearItem()
        nextResumePosition = nil
        current = nil
        nowPlayingArtwork = nil
        expanded = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        listeningSync?.cancel()
        listeningSync = nil
        owner = key
        studioPlays.useAccount(library.account, guestOwner: owner)
        restoreHistory()
        restoreSession()
        for entry in library.entries.values { applyProgress(entry) }
    }

    private func closePlayer() {
        clearItem()
        studioPlays.select(nil)
        nextResumePosition = nil
        current = nil
        savedShow = nil
        expanded = false
        nowPlayingArtwork = nil
        listeningSync?.cancel()
        listeningSync = nil
        #if os(iOS)
        setSleepTimer(.off)
        queue = PlaybackQueue()
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        setAudioSession(active: false)
    }

    private func applyProgress(_ entry: CloudEntry) {
        guard owner == libraryOwner,
              let revision = entry.value.winner, let action = revision.action.playback else { return }
        guard let episode = revision.action.episode else { return }
        guard history.appliedCloudRevision?[episode.id] != revision.id else { return }
        let offset = action == .position && revision.action.transferredTo == nil ? revision.action.seconds : 0
        if revision.action.transferredTo != nil {
            history.clearLocalStatus(episode.id)
        } else if action == .position {
            history.record(offset, for: episode)
        } else {
            history.removePosition(episode.id)
        }
        if history.appliedCloudRevision == nil { history.appliedCloudRevision = [:] }
        history.appliedCloudRevision?[episode.id] = revision.id
        if !publishingProgress, current?.id == episode.id {
            nextResumePosition = offset
            if !playing, !loading {
                position = offset
                if engine.currentItem != nil { clearItem() }
            }
            saveSession()
        }
        persist()
    }

    private func publishProgress(_ action: ListeningAction, _ episode: Episode, seconds: Double = 0) {
        guard owner == libraryOwner else { return }
        if episode.id == current?.id { nextResumePosition = nil }
        publishingProgress = true
        defer { publishingProgress = false }
        library.writeAction(LibraryAction(episode: episode.offlineMetadata, playback: action, seconds: seconds))
    }

    private var sessionKey: String { "playbackSession.v1." + owner }

    private func restoreSession() {
        #if os(iOS)
        let session = UserDefaults.standard.data(forKey: sessionKey).flatMap {
            try? JSONDecoder().decode(PlaybackSession.self, from: $0)
        }
        queue = session?.queue ?? PlaybackQueue()
        needsLegacyContinuation = session?.needsContinuation ?? (session?.episode != nil && session?.queue == nil)
        current = session?.episode
        savedShow = session?.show
        source = session?.source ?? .latestEpisodes
        duration = session?.duration ?? 0
        position = session?.position ?? 0
        lastSave = position
        speed = session?.speed ?? 1
        pruneFinishedUpcoming()
        #endif
    }

    private func saveSession() {
        #if os(iOS)
        let session = PlaybackSession(episode: current?.offlineMetadata, queue: queue,
                                      needsContinuation: needsLegacyContinuation, show: currentShow,
                                      source: source, position: nextResumePosition ?? position, duration: duration, speed: speed)
        if let data = try? JSONEncoder().encode(session) {
            UserDefaults.standard.set(data, forKey: sessionKey)
        }
        #endif
    }

    private var historyKey: String { "listening.v1." + owner }
    private func restoreHistory() {
        let data = UserDefaults.standard.data(forKey: historyKey)
        history = data.flatMap { try? JSONDecoder().decode(ListeningHistory.self, from: $0) } ?? ListeningHistory()
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: historyKey) }
    }

    func isFinished(_ episode: Episode) -> Bool {
        if let entry = library.entries[CloudEntry.name(member: library.libraryMember, episode: episode.id, bookmark: false)] {
            return entry.isFinished(serverPlayed: library.wasPlayed(episode))
        }
        return history.isFinished(episode.id, serverPlayed: library.wasPlayed(episode))
    }

    func mark(_ episode: Episode, played: Bool) {
        guard owner == libraryOwner else { return }
        publishProgress(played ? .finished : .reset, episode)
        if played {
            history.finish(episode.id)
            #if os(iOS)
            pruneFinishedUpcoming()
            #endif
        } else {
            history.markUnplayed(episode.id)
        }
        persist()
        if current?.id == episode.id {
            clearItem()
            studioPlays.select(nil)
            position = played ? duration : 0
            saveSession()
            publishNowPlaying()
            setAudioSession(active: false)
        }
        synchronizeListening()
    }

    func refreshListeningWhileActive() async {
        guard let account = library.account else { return }
        useAccount()
        while !Task.isCancelled, library.account == account {
            synchronizeListening()
            await listeningSync?.value
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    private func samplePlay(rate: Float = 0, checkpoint: Bool = false) {
        guard studioPlays.needsSamples, owner == libraryOwner, pendingSeekPosition == nil,
              engine.currentItem != nil else { return }
        let reached = studioPlays.sample(position: engine.currentTime().seconds, rate: rate)
        if reached || checkpoint || rate == 0, let current,
           let started = studioPlays.takeHistoryCheckpoint(for: current.id) {
            library.recordListening(current, started: started)
        }
        if reached { sendPendingPlays() }
    }

    private func sendPendingPlays() {
        guard studioPlays.hasPending, owner == libraryOwner else { return }
        Task {
            await studioPlays.flush { account, play in
                guard library.account == account else { throw CancellationError() }
                let source = try await library.sessionForRequest()
                guard source === library.session, library.account == account else { throw CancellationError() }
                try await source.recordPlay(feed: play.feed, item: play.item, account: account)
            }
        }
    }

    private func synchronizeListening() {
        sendPendingPlays()
        guard let account = library.account, owner == libraryOwner, listeningSync == nil else { return }
        listeningSync = Task {
            defer { if !Task.isCancelled { listeningSync = nil } }
            do {
                let source = try await library.refreshPlayed(for: account)
                #if os(iOS)
                guard !Task.isCancelled, owner == libraryOwner, source === library.session else { return }
                pruneFinishedUpcoming()
                #endif
                var failed = [String: CloudEntry.StudioMark]()
                while !Task.isCancelled, library.account == account {
                    let pending = library.pendingStudioMarks.filter { failed[$0.key] != $0.value }
                    if pending.isEmpty { return }
                    for (id, mark) in pending {
                        guard library.pendingStudioMarks[id] == mark else { continue }
                        let played = mark.played
                        do { try await library.updatePlayed(played, id: id, using: source) }
                        catch LibraryError.missingResource { failed[id] = mark; continue }
                        try Task.checkCancellation()
                        guard library.account == account, source === library.session else { return }
                        try library.acknowledgeStudioMark(mark, episode: id)
                        history.acknowledge(id, played: played)
                        persist()
                    }
                }
            } catch {
                // Keep outstanding marks in this account's history for the next online sync.
            }
        }
    }

    func save(publish: Bool = false) {
        guard let current, !loading, engine.currentItem != nil else { return }
        if publish && playing { samplePlay(rate: speed, checkpoint: true) }
        let seconds = pendingSeekPosition ?? engine.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        position = seconds
        savePosition(for: current, publish: publish)
    }

    private func savePosition(for episode: Episode, publish: Bool, manualSeek: Bool = false) {
        if manualSeek { nextResumePosition = nil }
        saveSession()
        guard history.shouldSavePosition(position, for: episode, manualSeek: manualSeek) else { return }
        lastSave = position
        // A pause or background save from this player can arrive after completion on another device.
        guard manualSeek || !isFinished(episode) else { return }
        let canRecord = nextResumePosition == nil
        let firstProgress = canRecord && !history.hasStarted(episode)
        if canRecord {
            history.record(position, for: episode)
            persist()
        }
        // Publish checkpoints during long uninterrupted guest playback as well as on pause.
        let guestCheckpoint: Bool
        if library.account == nil, canRecord {
            let key = CloudEntry.name(member: CloudEntry.guest, episode: episode.id, bookmark: false)
            let previous = library.entries[key]?.value.winner?.action.seconds ?? 0
            guestCheckpoint = abs(position - previous) >= 30
        } else { guestCheckpoint = false }
        if publish || firstProgress || guestCheckpoint {
            publishProgress(.position, episode, seconds: position)
        }
    }

    func playbackPosition(for episode: Episode) -> Double {
        guard !isFinished(episode), history.hasStarted(episode) else { return 0 }
        if current?.id == episode.id && !loading && engine.currentItem != nil { return position }
        return history.resume(episode)
    }

    #if os(iOS)
    func setSleepTimer(_ timer: SleepTimer) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = timer
        guard case let .interval(_, deadline) = timer else { return }
        sleepTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            self?.checkSleepTimer()
        }
    }

    func checkSleepTimer() {
        guard sleepTimer.expired else { return }
        setSleepTimer(.off)
        guard canPause || loading || playbackRequested else { return }
        pause()
        // A pending end notification must not advance the queue after the deadline.
        clearItem()
        setAudioSession(active: false)
    }

    private func pruneFinishedUpcoming() {
        if queue.removeFinished(fromUpcoming: isFinished) { saveSession() }
    }

    func candidates(after episode: Episode, from source: QueueSource, in rows: [Episode]) -> [Episode] {
        if source == .history { return [] }
        if case .investigation = source {
            return queue.candidates(after: episode, in: rows, towardStart: false, limit: rows.count, finished: isFinished)
        }
        let towardStart: Bool
        if case .show = source { towardStart = true } else { towardStart = false }
        return queue.candidates(after: episode, in: rows, towardStart: towardStart, finished: isFinished)
    }

    func catalogContinuation(after episode: Episode, from source: QueueSource,
                             context: EpisodeListContext? = nil) -> [Episode] {
        switch context {
        case .searchResults(let results), .orderedResults(let results):
            return candidates(after: episode, from: source, in: results.map(library.currentEpisode))
        default: break
        }
        let rows: [Episode]
        switch source {
        case .latestEpisodes: rows = library.feed
        case .show(let id): rows = library.episodes[id] ?? []
        case .saved: rows = library.savedEpisodes
        case .downloaded: rows = library.collection.downloaded
        case .investigation(let id): rows = library.homeEpisodes(for: .investigation(id), player: self)
        case .search, .home, .history: rows = []
        }
        if case .catalog(let query) = context {
            return candidates(after: episode, from: source, in: query.results(in: rows, isFinished: isFinished))
        }
        return candidates(after: episode, from: source, in: rows)
    }

    func migrateContinuationIfAvailable() {
        guard needsLegacyContinuation, let current else { return }
        switch source {
        case .latestEpisodes: guard library.ready && library.archiveReady else { return }
        case .show(let id): guard library.episodes[id] != nil else { return }
        default: break
        }
        needsLegacyContinuation = false
        queue.begin(current, followedBy: catalogContinuation(after: current, from: source))
        saveSession()
    }

    func prepareRestoredContinuation() async {
        guard needsLegacyContinuation, let current else { return }
        if case .show(let id) = source, let show = library.shows.first(where: { $0.id == id }) {
            try? await library.load(show)
        }
        guard !Task.isCancelled, self.current?.id == current.id else { return }
        migrateContinuationIfAvailable()
    }

    func enqueue(_ episode: Episode, first: Bool) {
        guard episode.id != current?.id else { return }
        queue.enqueue(episode, first: first)
        saveSession()
    }

    func remove(_ episode: Episode, from section: PlaybackQueueSection) {
        queue.remove(episode, from: section)
        saveSession()
    }

    func clearQueue() {
        queue.clear()
        saveSession()
    }

    func reorder(_ episodes: [Episode], in section: PlaybackQueueSection) {
        queue.reorder(episodes, in: section)
        saveSession()
    }

    func move(_ episode: Episode, to target: Episode, in section: PlaybackQueueSection) {
        queue.move(episode, to: target, in: section)
        saveSession()
    }

    func play(_ episode: Episode, in section: PlaybackQueueSection) {
        guard library.hasAccess(to: episode) else { message = LibraryError.locked.errorDescription; return }
        migrateContinuationIfAvailable()
        needsLegacyContinuation = false
        queue.consume(episode, from: section)
        start(episode, from: source)
    }
    #endif

    func toggle(_ episode: Episode, from source: QueueSource, following: [Episode]? = nil) {
        guard !library.unavailableIDs.contains(episode.id) else { message = LibraryError.removedResource.errorDescription; return }
        guard !episode.locked else { message = LibraryError.locked.errorDescription; return }
        guard current?.id != episode.id || !loading else { return }
        if current?.id == episode.id && resumeAfterInterruption { pause(); return }
        expanded = false
        // Only a deliberate selection starts over after a removal. Transport callbacks,
        // stream retries and ordinary pauses cannot resurrect the deleted session.
        if !playing, current?.id == episode.id, let started = studioPlays.sessionStart,
           !library.entries.acceptsListen(episode.id, started: started, member: library.libraryMember) {
            studioPlays.select(nil)
            studioPlays.select(episode)
        }
        #if os(iOS)
        let replay = engine.currentItem == nil && isFinished(episode) && position >= duration
        if current?.id == episode.id && !replay {
            if !playing, source == .history {
                self.source = source
                needsLegacyContinuation = false
                queue.begin(episode, followedBy: [])
                saveSession()
            } else if !playing, case .investigation = source, let following {
                self.source = source
                needsLegacyContinuation = false
                queue.begin(episode, followedBy: following)
                saveSession()
            }
            toggle()
            return
        }
        needsLegacyContinuation = false
        queue.begin(episode, followedBy: following ?? catalogContinuation(after: episode, from: source))
        #else
        if current?.id == episode.id {
            self.source = source
            saveSession()
            toggle()
            return
        }
        #endif
        start(episode, from: source)
    }

    private func start(_ episode: Episode, from queue: QueueSource, at offset: Double? = nil, useOriginalStream: Bool = false) {
        #if os(iOS)
        if !playing && !loading { checkSleepTimer() }
        #endif
        if playing { save(publish: true) }
        let replay = isFinished(episode)
        clearItem()
        if replay && !useOriginalStream { studioPlays.select(nil) }
        studioPlays.select(episode)
        nextResumePosition = nil
        if current?.id != episode.id { savedShow = nil }
        current = episode
        source = queue
        nowPlayingArtwork = nil
        if offset == nil { duration = episode.duration }
        position = offset ?? (isFinished(episode) ? 0 : history.resume(episode))
        saveSession()
        lastSave = history.hasStarted(episode) ? position : 0
        loading = true
        publishNowPlaying()
        loadTask = Task {
            do {
                let url: URL
                if let local = library.collection.localURL(episode.id) { url = local }
                else if let streamURL = episode.streamURL { url = streamURL }
                else { url = try await library.sessionForRequest().stream(for: episode) }
                try Task.checkCancellation()
                let activation = setAudioSession(active: true)
                #if os(iOS)
                let stream = useOriginalStream ? nil : await MP3ArtworkStream.prepare(url)
                if Task.isCancelled {
                    stream?.invalidate()
                    return
                }
                artworkStream = stream
                let item = stream?.makeItem() ?? AVPlayerItem(url: url)
                #else
                let item = AVPlayerItem(url: url)
                #endif
                engine.replaceCurrentItem(with: item)
                observe(item)
                if position > 0 {
                    let finished = await item.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                                                   toleranceBefore: .zero, toleranceAfter: .zero)
                    guard finished else { throw LibraryError.noAudio }
                }
                try await activation.value
                try Task.checkCancellation()
                #if os(iOS)
                checkSleepTimer()
                try Task.checkCancellation()
                #endif
                if replay {
                    history.markUnplayed(episode.id)
                    persist()
                    publishProgress(.replay, episode)
                    synchronizeListening()
                }
                playCurrentItem()
                loadArtwork(for: episode)
            } catch {
                guard !Task.isCancelled else { return }
                #if os(iOS)
                if retryOriginalStream() { return }
                #endif
                clearItem()
                publishNowPlaying()
                message = AppLocalization.string("Couldn’t start this episode. Try again.")
            }
        }
    }

    #if os(iOS)
    // A CDN can stop honoring Range or change the file after the initial probe.
    // Retry once through the standard player, retaining the current queue and position.
    private func retryOriginalStream() -> Bool {
        guard artworkStream != nil, let current, loading || playbackRequested else { return false }
        start(current, from: source, at: pendingSeekPosition ?? position, useOriginalStream: true)
        return true
    }
    #endif

    private func observe(_ item: AVPlayerItem) {
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item, queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.engine.currentItem === item else { return }
                self.didFinish()
            }
        }
        failureObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.engine.currentItem === item else { return }
                #if os(iOS)
                if self.retryOriginalStream() { return }
                #endif
                self.clearItem()
                self.publishNowPlaying()
                self.message = AppLocalization.string("Couldn’t play the audio. Check your connection and try again.")
            }
        }
    }

    private func didFinish() {
        guard let current else { return }
        samplePlay()
        studioPlays.select(nil)
        publishProgress(.finished, current)
        history.finish(current.id)
        persist()
        synchronizeListening()
        clearItem() // Detach the finished item before starting its successor or saving progress.
        position = duration
        saveSession()
        publishNowPlaying()
        #if os(iOS)
        if sleepTimer == .endOfEpisode || sleepTimer.expired {
            setSleepTimer(.off)
            setAudioSession(active: false)
            return
        }
        migrateContinuationIfAvailable()
        while let next = queue.manual.first {
            if !library.hasAccess(to: next) {
                queue.consume(next, from: .manual)
                continue
            }
            play(next, in: .manual)
            return
        }
        while let next = queue.upcoming.first {
            if library.hasAccess(to: next) && !isFinished(next) {
                play(next, in: .upcoming)
                return
            }
            queue.remove(next, from: .upcoming)
        }
        saveSession()
        setAudioSession(active: false)
        #else
        // A newly followed show's archive may still be arriving when playback ends.
        loadTask = Task {
            do {
                let ordered: [Episode]
                switch source {
                case .homeList(let items): ordered = items
                case .saved: ordered = library.savedEpisodes
                case .downloaded: ordered = library.collection.downloaded
                case .latestEpisodes:
                    if !library.archiveReady { try await library.loadArchive() }
                    ordered = library.feed
                case .show(let id):
                    if let show = library.shows.first(where: { $0.id == id }) { try await library.load(show) }
                    ordered = library.episodes[id] ?? []
                }
                try Task.checkCancellation()
                let next: Episode?
                if case .homeList = source, let index = ordered.firstIndex(where: { $0.id == current.id }) {
                    next = ordered.dropFirst(index + 1).first { !$0.locked && !isFinished($0) }
                } else {
                    next = Episode.next(after: current, in: ordered, finished: isFinished)
                }
                if let next {
                    start(next, from: source)
                } else {
                    setAudioSession(active: false)
                }
            } catch {
                if !Task.isCancelled { message = AppLocalization.string("Couldn’t load the next episode.") }
            }
        }
        #endif
    }

    private func clearItem() {
        resumeAfterInterruption = false
        samplePlay()
        playbackRequested = false
        pendingSeekPosition = nil
        artworkTask?.cancel()
        artworkTask = nil
        loadTask?.cancel()
        loadTask = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        failureObserver = nil
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        #if os(iOS)
        artworkStream?.invalidate()
        artworkStream = nil
        #endif
        playing = false
        loading = false
    }

    func toggle() {
        if canPause || loading { pause() } else { resume() }
    }

    private func resume() {
        guard let current, !loading, !playing else { return }
        resumeAfterInterruption = false
        #if os(iOS)
        checkSleepTimer()
        #endif
        guard engine.currentItem != nil else {
            #if os(watchOS)
            start(current, from: source)
            #else
            start(current, from: source, at: isAtEnd ? 0 : position)
            #endif
            return
        }
        loading = true
        loadTask = Task {
            do {
                try Task.checkCancellation()
                try await setAudioSession(active: true).value
                try Task.checkCancellation()
                playCurrentItem()
            } catch {
                guard !Task.isCancelled else { return }
                loading = false
                #if os(watchOS)
                message = AppLocalization.string("Check the audio output on your watch and try again.")
                #else
                message = AppLocalization.string("Couldn’t start this episode. Try again.")
                #endif
            }
        }
    }

    @discardableResult
    private func setAudioSession(active: Bool) -> Task<Void, Error> {
        // Finish the previous transition before changing the shared session again.
        let previous = audioSessionTask
        let transition = Task.detached(priority: .userInitiated) {
            _ = await previous?.result
            let session = AVAudioSession.sharedInstance()
            if active {
                #if os(watchOS)
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
                try session.setPrefersInterruptionOnRouteDisconnect(true)
                guard try await session.activate(options: []) else { throw LibraryError.noAudio }
                #else
                // Allow navigation prompts to duck playback like music.
                try session.setCategory(.playback, mode: .default)
                try session.setPrefersInterruptionOnRouteDisconnect(true)
                #if compiler(>=6.4)
                if #available(iOS 27, *) {
                    guard try await session.activate(options: []) else { throw LibraryError.noAudio }
                    return
                }
                #endif
                try session.setActive(true)
                #endif
            } else {
                #if compiler(>=6.4)
                if #available(iOS 27, watchOS 27, *) {
                    _ = try await session.deactivate(options: .notifyOthersOnDeactivation)
                    return
                }
                #endif
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        audioSessionTask = transition
        return transition
    }

    private func playCurrentItem() {
        playbackRequested = true
        samplePlay(rate: speed)
        engine.defaultRate = speed
        engine.play()
        updateTransport()
    }

    private func updateTransport() {
        // A callback for a replaced item can arrive during the next item's initial seek.
        guard playbackRequested else { return }
        let status = engine.timeControlStatus
        // A resume can briefly report paused while the requested rate is already positive.
        playing = status == .playing
        loading = status == .waitingToPlayAtSpecifiedRate || (status == .paused && engine.rate > 0)
        samplePlay(rate: playing ? speed : 0)
        if pendingSeekPosition == nil {
            let seconds = engine.currentTime().seconds
            if seconds.isFinite { position = seconds }
        }
        publishNowPlaying()
    }

    private func pause() {
        resumeAfterInterruption = false
        let wasPlaying = playing
        samplePlay()
        if loading && !playbackRequested { clearItem() }
        playbackRequested = false
        engine.pause()
        loading = false
        playing = false
        save(publish: wasPlaying)
        publishNowPlaying()
    }

    func seek(_ seconds: Double) {
        guard !loading, let current, seconds.isFinite else { return }
        #if os(watchOS)
        guard engine.currentItem != nil else { return }
        #endif
        samplePlay()
        position = min(max(0, seconds), max(duration, 0))
        savePosition(for: current, publish: true, manualSeek: true)
        guard let item = engine.currentItem, pendingSeekPosition != position else { return }
        let requestedPosition = position
        pendingSeekPosition = requestedPosition
        let target = CMTime(seconds: requestedPosition, preferredTimescale: 600)
        engine.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.engine.currentItem === item, self.pendingSeekPosition == requestedPosition else { return }
                self.pendingSeekPosition = nil
                self.samplePlay(rate: self.playing ? self.speed : 0)
                guard finished else { return }
                self.publishNowPlaying()
            }
        }
    }

    func setSpeed(_ value: Float) {
        samplePlay(rate: playing ? value : 0)
        speed = value
        saveSession()
        if playbackRequested && (playing || loading) {
            engine.defaultRate = value
            engine.play()
        }
        publishNowPlaying()
    }

    private func updateClock() {
        guard !loading, pendingSeekPosition == nil, let item = engine.currentItem else { return }
        samplePlay(rate: playing ? speed : 0)
        let seconds = item.currentTime().seconds
        if item.duration.seconds.isFinite { duration = item.duration.seconds }
        if seconds.isFinite {
            position = seconds
            if abs(seconds - lastSave) >= 5 { save() }
        }
    }

    private func loadArtwork(for episode: Episode) {
        let show = library.show(for: episode)
        #if os(watchOS)
        guard let address = WatchArtwork.address(episode.artwork, show?.artwork), let url = URL(string: address) else { return }
        artworkTask = Task { [weak self] in
            guard let image = await WatchArtwork.shared.image(at: url), !Task.isCancelled,
                  let self, current?.id == episode.id else { return }
            nowPlayingArtwork = Self.makeArtwork(from: image)
            publishNowPlaying()
        }
        #else
        guard let address = episode.artwork ?? show?.artwork, let url = URL(string: address) else { return }
        artworkTask = Task { [weak self] in
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled, let self, current?.id == episode.id,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let image = UIImage(data: data) else { return }
            nowPlayingArtwork = Self.makeArtwork(from: image)
            publishNowPlaying()
        }
        #endif
    }

    private nonisolated static func makeArtwork(from image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func publishNowPlaying() {
        guard let current else { return }
        let advancing = playing && engine.timeControlStatus == .playing
        let elapsed = advancing ? engine.currentTime().seconds : position
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.name,
            MPMediaItemPropertyArtist: library.show(for: current)?.name ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: pendingSeekPosition ?? (elapsed.isFinite ? elapsed : position),
            MPNowPlayingInfoPropertyPlaybackRate: advancing ? engine.rate : 0
        ]
        info[MPMediaItemPropertyArtwork] = nowPlayingArtwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func installCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        commands.stopCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        commands.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        commands.skipBackwardCommand.preferredIntervals = [15]
        commands.skipForwardCommand.preferredIntervals = [30]
        for (command, offset) in [(commands.skipBackwardCommand, -15.0), (commands.skipForwardCommand, 30.0)] {
            command.addTarget { [weak self] _ in
                Task { @MainActor in if let self { self.seek(self.position + offset) } }
                return .success
            }
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor in self?.seek(seconds) }
            return .success
        }
    }
}
