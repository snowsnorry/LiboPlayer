import Foundation
import Observation

private extension LibraryAction {
    var savedEpisode: Episode? {
        bookmark == true && transferredTo == nil ? episode : nil
    }
}

@Observable @MainActor
final class PodcastLibrary {
    private(set) var homeItems: [String: Episode] = [:]
    private(set) var missingHomeItems = Set<String>()
    #if os(iOS)
    private(set) var premieres = PremiereBatch(selections: [], cached: PremiereCache())
    #endif

    private func prepareHomeItems(history: ListeningHistory, ids: Set<String>) {
        var known = homeItems
        for row in savedEpisodes + collection.downloaded where ids.contains(row.id) && known[row.id] == nil {
            known[row.id] = currentEpisode(row)
        }
        for row in home.weekly + home.editors {
            known[row.id] = currentEpisode(row)
        }
        for id in ids where known[id] == nil {
            if let cached = history.resumeEpisodes?[id] { known[id] = currentEpisode(cached) }
        }
        homeItems = known
    }

    #if os(watchOS)
    func prepareSelection(_ selection: StudioHome.Selection, history: ListeningHistory) -> Bool {
        prepareHomeItems(history: history, ids: Set(selection.episodeIDs))
        return selection.episodeIDs.allSatisfy { homeItems[$0] != nil }
    }
    #endif

    func loadHomeItems(history: ListeningHistory, selection: StudioHome.Selection? = nil) async {
        let source = session
        guard source.isAvailable else { return }
        let selectionIDs = Set(selection?.episodeIDs ?? home.selections.flatMap(\.episodeIDs))
        let ids = selection == nil ? selectionIDs.union(history.positions.keys) : selectionIDs
        prepareHomeItems(history: history, ids: ids)
        let known = homeItems
        missingHomeItems = []
        #if os(iOS)
        premieres.update(items: known)
        #endif
        let ordered = Array(selectionIDs) + ids.subtracting(selectionIDs)
        var remaining = ordered.filter { known[$0] == nil }.makeIterator()
        await withTaskGroup(of: (String, Episode?, Bool).self) { group in
            func enqueue(_ id: String) {
                group.addTask {
                    do { return (id, try await source.episode(id: id), false) }
                    catch LibraryError.removedResource { return (id, nil, true) }
                    catch { return (id, nil, false) }
                }
            }
            for _ in 0..<4 {
                if let id = remaining.next() { enqueue(id) }
            }
            for await (id, row, removed) in group {
                guard !Task.isCancelled, source === session else { group.cancelAll(); return }
                if let row { homeItems[id] = row } else if removed { missingHomeItems.insert(id) }
                #if os(iOS)
                premieres.receive(id: id, row: row)
                #endif
                if let next = remaining.next() { enqueue(next) }
            }
        }
        #if os(watchOS)
        if source === session, !Task.isCancelled {
            let retained = Set(home.selections.flatMap(\.episodeIDs)).union(history.positions.keys)
            watchCache.store(homeItems.filter { retained.contains($0.key) }.mapValues(\.offlineMetadata), key: "homeItems")
        }
        #endif
    }

    private(set) var shows: [Show] = []
    private(set) var currentCredential: StudioCredential?
    private(set) var cleanupNeedsRetry = false
    private let departedOwnersKey = "studio.pendingCloudAccountDepartures"
    private enum CloudIdentity {
        case unknown, verified(String?)

        func excludes(_ previous: String) -> Bool {
            if case .verified(let current) = self { return current != previous }
            return false
        }
    }
    @ObservationIgnored private var cloudIdentity = CloudIdentity.unknown
    var account: String? { currentCredential?.accountID }
    private(set) var needsReauthentication = false
    var isSignedIn: Bool { currentCredential?.signedIn == true }
    var profile: StudioProfile? { currentCredential?.profile }
    private(set) var followedShowCount = 0
    private(set) var subscriptions: [String: String] = [:] {
        didSet { followedShowCount = followedShows.count }
    }
    private(set) var episodes: [String: [Episode]] = [:]
    private(set) var feed: [Episode] = []
    private var serverPlayed: Set<String>?
    private(set) var updatingPlayed = Set<String>()
    let store: CloudStore?
    private struct GuestLocation: Codable {
        var cloud: String?
        var storage: String?
        var scope: String { cloud ?? "local" }
    }
    private var guestLocation = GuestLocation()
    private var guestCollection: EpisodeCollection
    private var legacyProgress = [String: LegacyProgress]()
    private var guestEntries: [String: CloudEntry] = [:]
    private var guestFollows: [String: String] {
        guestEntries.values.reduce(into: [:]) { result, entry in
            if let action = entry.value.winner?.action, action.following == true,
               action.transferredTo == nil, let show = action.show { result[show.id] = show.id }
        }
    }
    var hasGuestData: Bool {
        guard isSignedIn else { return false }
        let cutoff = guestEntries.clearedThrough(member: CloudEntry.guest)
        return !legacyProgress.isEmpty || !guestCollection.downloaded.isEmpty || guestEntries.values.contains {
            guard let action = $0.value.winner?.action, action.canTransfer else { return false }
            return action.listeningStart.map { $0 > cutoff } ?? true
        }
    }
    private(set) var importingGuest = false
    var libraryMember: String { account ?? CloudEntry.guest }
    var storageOwner: String? { currentCredential?.storageOwner ?? guestLocation.storage }
    var dataScope: String {
        if account == nil { return guestLocation.scope }
        if let cloud = currentCredential?.libraryAccount { return cloud }
        return "local"
    }
    var knownCloudSession: String?
    var knownCloudAccount: String?
    @ObservationIgnored var scheduleCloud: (() -> Void)?
    @ObservationIgnored var queueCloudEntry: ((CloudEntry, String) -> Void)?
    @ObservationIgnored var progressChanged: ((CloudEntry) -> Void)?
    @ObservationIgnored var finalPlayback: (() -> LibraryAction?)?
    @ObservationIgnored var leavingOwner: (() -> Void)?
    @ObservationIgnored var ownerChanged: (() -> Void)?
    @ObservationIgnored var stopPlayback: (() -> Void)?
    @ObservationIgnored var cancelWatchDownloads: (() -> Void)?
    private var downloads: [String: Task<Void, Error>] = [:]
    private(set) var unavailableIDs = Set<String>()
    private(set) var entries: [String: CloudEntry] = [:]
    private(set) var identityGeneration = UUID()
    private var sessionLoad: Task<StudioSession, Error>?
    var busy: Bool { sessionLoad != nil }
    private(set) var ready = false
    private(set) var changing = Set<String>()
    var message: String?
    private(set) var session = StudioSession()
    @ObservationIgnored private var pending: [String: Task<[Episode], Error>] = [:]

    private(set) var collection: EpisodeCollection

    init() {
        store = try? CloudStore()
        let initialShelf = EpisodeCollection(account: nil)
        guestCollection = initialShelf
        collection = initialShelf
        do { try EpisodeCollection.launchStagingCleanup.get() }
        catch { message = LibraryError.message(for: error) }
        do {
            try finishCleanup()
            let saved = try StudioCredential.saved()
            // Legacy credentials predate the cloud session and its ownership.
            if let saved, !saved.signedIn || saved.sessionID != nil {
                currentCredential = saved
            }
            guestLocation = try store?.get(GuestLocation.self, "guest", "location") ?? GuestLocation()
            guestCollection = EpisodeCollection(account: guestLocation.storage)
            collection = account == nil ? guestCollection : EpisodeCollection(account: storageOwner)
            try loadGuestLibrary()
            serverPlayed = Self.cachedPlayed(for: storageOwner)
            try loadEntries()
        } catch { message = LibraryError.message(for: error) }
        if let error = collection.loadError { message = error.localizedDescription }
        #if os(watchOS)
        restoreWatchCatalog()
        #endif
    }

    var home: StudioHome {
        #if os(watchOS)
        return cachedHome ?? StudioHome()
        #else
        return session.home
        #endif
    }

    var topShows: [Show] {
        let index = Dictionary(shows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return home.topIDs.compactMap { index[$0] }
    }

    private func listeningRows(_ player: PodcastPlayer) -> [Episode] {
        let history = player.history
        let recent = history.recentIDs ?? []
        let older = Set(history.positions.keys).subtracting(recent).sorted()
        return (recent + older).compactMap { id in
            guard let item = homeItems[id] ?? history.resumeEpisodes?[id] ?? (player.current?.id == id ? player.current : nil),
                  history.hasStarted(item), !player.isFinished(item) else { return nil }
            return session.isAvailable ? session.withCurrentAccess(item) : item
        }
    }

    func homeEpisodes(for section: HomeSection, player: PodcastPlayer) -> [Episode] {
        switch section {
        case .listening: listeningRows(player)
        case .editors: home.editors
        case .weekly: home.weekly
        case .selection(let id): home.selections.first { $0.id == id }?.episodeIDs.compactMap { homeItems[$0] } ?? []
        case .investigation(let id):
            if let season = home.investigations.first(where: { $0.id == id }) {
                season.orderedEpisodes(in: episodes[season.showID] ?? [])
            } else { [] }
        default: []
        }
    }

    var followedShows: [Show] {
        let followed = shows.filter { subscriptions[$0.id] != nil }
        guard account == nil, !ready else { return followed }
        let known = Set(followed.map(\.id))
        return followed + guestEntries.values.compactMap { entry in
            guard let action = entry.value.winner?.action, action.following == true, action.transferredTo == nil,
                  let show = action.show, !known.contains(show.id) else { return nil }
            return show
        }
    }
    #if os(watchOS)
    private var cachedHome: StudioHome?
    private var pageLoad: Task<Void, Error>?
    private var watchPage: Data?
    private(set) var showsLoaded = false
    private var subscriptionsLoaded = false
    var hasWatchHome: Bool { cachedHome != nil }
    var updatingWatchHome: Bool { pageLoad != nil }

    private func updateWatchAccess() {
        guard session.isAvailable else { return }
        if var home = cachedHome {
            home.editors = home.editors.map(session.withCurrentAccess)
            home.weekly = home.weekly.map(session.withCurrentAccess)
            cachedHome = home
        }
        homeItems = homeItems.mapValues(session.withCurrentAccess)
    }

    // The public page contains both the home sections and the full show index.
    // Share the download, but defer building the index until a screen needs it.
    func loadWatchHome() async throws {
        guard !showsLoaded, watchPage == nil else { return }
        if let pageLoad { return try await pageLoad.value }
        let generation = identityGeneration
        let load = Task {
            defer { if generation == identityGeneration { pageLoad = nil } }
            let page = try await session.publicPage()
            let parsed = try await Task.detached {
                try StudioPayload.watchHome(from: page)
            }.value
            try Task.checkCancellation()
            guard generation == identityGeneration else { throw CancellationError() }
            watchPage = page
            cachedHome = parsed
            updateWatchAccess()
            var offline = home
            offline.editors = offline.editors.map(\.offlineMetadata)
            offline.weekly = offline.weekly.map(\.offlineMetadata)
            watchCache.store(offline, key: "home")
        }
        pageLoad = load
        try await load.value
    }

    func loadWatchShows() async throws {
        guard !showsLoaded else { return }
        let generation = identityGeneration
        try await loadWatchHome()
        try Task.checkCancellation()
        guard generation == identityGeneration else { throw CancellationError() }
        guard let page = watchPage else { return }
        let rows = try await Task.detached { try StudioPayload.shows(from: page) }.value
        try Task.checkCancellation()
        guard generation == identityGeneration else { throw CancellationError() }
        shows = rows
        followedShowCount = followedShows.count
        showsLoaded = true
        watchPage = nil
        cacheWatchShows()
    }

    func loadWatchSubscriptions() async throws {
        guard account != nil, !subscriptionsLoaded else { return }
        let source = try await sessionForRequest()
        let rows = try await source.readSubscriptions()
        try Task.checkCancellation()
        guard source === session else { throw CancellationError() }
        subscriptions = rows
        subscriptionsLoaded = true
        rebuildFeed()
        cacheWatchShows()
    }

    private func cacheWatchShows() {
        guard showsLoaded else { return }
        let catalog = Catalog(account: account, shows: shows, categories: [],
                              subscriptions: subscriptions, played: Array(serverPlayed ?? []))
        watchCache.store(catalog, key: "catalog")
    }

    private var cachedArchives = Set<String>()
    private var watchCache: WatchCatalogCache { WatchCatalogCache(account: storageOwner) }

    // Never treat cached metadata as a validated studio session or a credential.
    @discardableResult
    func restoreWatchCatalog() -> Bool {
        if cachedHome == nil {
            cachedHome = watchCache.read(StudioHome.self, key: "home")
            homeItems = watchCache.read([String: Episode].self, key: "homeItems") ?? [:]
        }
        guard let cached = watchCache.read(Catalog.self, key: "catalog"), cached.account == account else { return false }
        if !showsLoaded {
            shows = cached.shows
            if !subscriptionsLoaded { subscriptions = account == nil ? guestFollows : cached.subscriptions }
            if serverPlayed == nil { serverPlayed = Set(cached.played) }
        }
        return true
    }

    func restoreWatchArchives(_ shows: [Show]) -> Bool {
        var restored = false
        for show in shows where episodes[show.id] == nil {
            if let rows = watchCache.read([Episode].self, key: "show." + show.id) {
                episodes[show.id] = rows
                cachedArchives.insert(show.id)
                restored = true
            }
        }
        if restored { rebuildFeed() }
        return shows.isEmpty || shows.contains { episodes[$0.id] != nil }
    }

    #endif

    func show(for episode: Episode) -> Show? {
        if let show = shows.first(where: { $0.id == episode.showID }) ?? collection.cachedShow(episode.showID) { return show }
        let key = CloudEntry.historyName(member: libraryMember, episode: episode.id)
        return entries[key]?.value.winner?.action.show ?? entries.values.first { $0.value.winner?.action.show?.id == episode.showID }?.value.winner?.action.show
    }

    private(set) var savedEpisodeCount = 0

    var savedEpisodes: [Episode] {
        return entries.values.compactMap {
            guard let episode = $0.value.winner?.action.savedEpisode else { return nil }
            return session.isAvailable ? session.withCurrentAccess(episode) : episode
        }.sorted(by: Episode.precedes)
    }

    func isSaved(_ id: String) -> Bool {
        let action = entries[CloudEntry.name(member: libraryMember, episode: id, bookmark: true)]?.value.winner?.action
        return action?.bookmark == true && action?.transferredTo == nil
    }

    func checkSavedAvailability() async {
        let source = session
        guard source.isAvailable else { return }
        #if os(watchOS)
        let removedShows = home.removedShowIDs ?? []
        #else
        let removedShows = source.removedShows
        #endif
        setAvailability(Set(savedEpisodes.filter { removedShows.contains($0.showID) }.map(\.id)), removed: true)
        for episode in savedEpisodes where !removedShows.contains(episode.showID) {
            do {
                _ = try await source.episode(id: episode.id)
                guard !Task.isCancelled, source === session else { return }
                setAvailability([episode.id], removed: false)
            } catch LibraryError.removedResource {
                guard !Task.isCancelled, source === session else { return }
                setAvailability([episode.id], removed: true)
            } catch { if Task.isCancelled || source !== session { return } }
        }
    }

    private func setAvailability(_ ids: Set<String>, removed: Bool) {
        let updated = removed ? unavailableIDs.union(ids) : unavailableIDs.subtracting(ids)
        guard updated != unavailableIDs else { return }
        do {
            try store?.put(updated, "unavailable", storageOwner ?? "guest")
            unavailableIDs = updated
        } catch { message = LibraryError.message(for: error) }
    }

    private func loadEntries() throws {
        unavailableIDs = try store?.get(Set<String>.self, "unavailable", storageOwner ?? "guest") ?? []
        entries = [:]
        defer {
            savedEpisodeCount = entries.values.reduce(into: 0) { count, entry in
                if entry.value.winner?.action.savedEpisode != nil { count += 1 }
            }
        }
        guard let account else { entries = guestEntries; subscriptions = guestFollows; return }
        guard let store else { throw LibraryError.unavailable }
        for entry in try store.all(CloudEntry.self, "entries/" + dataScope) where entry.member == account {
            entries[entry.name] = entry
        }
    }

    func apply(_ entry: CloudEntry, scope: String) {
        if scope == guestLocation.scope, entry.member == CloudEntry.guest {
            guestEntries[entry.name] = entry
            if account == nil, entry.value.winner?.action.following != nil {
                subscriptions = guestFollows
                rebuildFeed()
            }
        }
        guard scope == dataScope, entry.member == libraryMember else { return }
        let previous = entries.updateValue(entry, forKey: entry.name)
        let changed = previous?.value != entry.value
        if changed, entry.value.winner?.action.bookmark != nil {
            let wasSaved = previous?.value.winner?.action.savedEpisode != nil
            let isSaved = entry.value.winner?.action.savedEpisode != nil
            if wasSaved != isSaved { savedEpisodeCount += isSaved ? 1 : -1 }
        }
        if changed, entry.value.winner?.action.playback != nil { progressChanged?(entry) }
    }

    func writeAction(_ action: LibraryAction) {
        guard account != nil || action.playback == nil || (action.episode?.locked == false && action.episode?.access == nil) else { return }
        writeActions([action])
    }

    private func writeActions(_ actions: [LibraryAction]) {
        do {
            guard let store else { throw LibraryError.unavailable }
            let changes = try store.transaction {
                try actions.map { action in
                    let serverPlayed = account != nil && action.playback == .position && action.episode.map(wasPlayed) == true
                    return try store.write(action, member: libraryMember, scope: "entries/" + dataScope, serverPlayed: serverPlayed)
                }
            }
            for entry in changes {
                apply(entry, scope: dataScope)
                queueCloudEntry?(entry, dataScope)
            }
        } catch { message = LibraryError.message(for: error) }
    }

    var pendingStudioMarks: [String: CloudEntry.StudioMark] {
        var result: [String: CloudEntry.StudioMark] = [:]
        for entry in entries.values {
            if let mark = entry.studioMark, let episode = entry.value.winner?.action.episode { result[episode.id] = mark }
        }
        return result
    }

    func acknowledgeStudioMark(_ mark: CloudEntry.StudioMark, episode: String) throws {
        guard let account, let store else { return }
        let name = CloudEntry.name(member: account, episode: episode, bookmark: false)
        guard var entry = entries[name], entry.studioMark == mark else { return }
        entry.studioMark = nil
        try store.put(entry, "entries/" + dataScope, name)
        entries[name] = entry
    }

    func currentEpisode(_ episode: Episode) -> Episode {
        var current = session.isAvailable ? session.withCurrentAccess(episode) : episode
        if account == nil && current.access != nil { current.locked = true }
        return current
    }

    func hasAccess(to episode: Episode) -> Bool {
        !currentEpisode(episode).locked
    }

    func setSaved(_ saved: Bool, for episode: Episode) {
        writeAction(LibraryAction(episode: episode.offlineMetadata, bookmark: saved, show: show(for: episode)))
    }

    func recordListening(_ episode: Episode, started: Double) {
        guard entries.acceptsListen(episode.id, started: started, member: libraryMember) else { return }
        writeAction(LibraryAction(episode: episode, show: show(for: episode), history: .listen(started: started)))
    }

    #if os(iOS)
    func removeFromHistory(_ episode: Episode) {
        writeAction(LibraryAction(history: .remove(episode.id)))
    }

    func clearListeningHistory() {
        // Retire known records and also fence older plays that have yet to arrive from offline devices.
        let removals = entries.values.compactMap { entry -> LibraryAction? in
            guard let action = entry.value.winner?.action, action.listeningStart != nil,
                  let episode = action.episode else { return nil }
            return LibraryAction(history: .remove(episode.id))
        }
        writeActions(removals + [LibraryAction(history: .clear)])
    }
    #endif

    func removeAllSavedEpisodes() {
        let removals = entries.values.compactMap { entry -> LibraryAction? in
            guard var action = entry.value.winner?.action, action.savedEpisode != nil else { return nil }
            action.bookmark = false
            return action
        }
        writeActions(removals)
    }

    func toggleDownload(_ episode: Episode) async {
        let shelf = collection
        do {
            if shelf.localURL(episode.id) != nil {
                try shelf.removeDownload(episode.id)
                return
            }
            try await download(episode, to: shelf)
        } catch {
            if shelf === collection { message = (error as? LibraryError)?.errorDescription ?? AppLocalization.string("Couldn’t update the download. Try again.") }
        }
    }

    func download(_ episode: Episode, to shelf: EpisodeCollection) async throws {
        guard collection === shelf else { throw CancellationError() }
        guard !unavailableIDs.contains(episode.id) else { throw LibraryError.removedResource }
        guard hasAccess(to: episode) else { throw LibraryError.locked }
        guard downloads[episode.id] == nil else { return }
        let generation = identityGeneration
        let task = Task { try await self.downloadFile(episode, to: shelf) }
        downloads[episode.id] = task
        defer { if generation == identityGeneration { downloads[episode.id] = nil } }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func downloadFile(_ episode: Episode, to shelf: EpisodeCollection) async throws {
        guard let download = shelf.beginDownload(episode.id) else { return }
        defer { shelf.endDownload(episode.id) }
        let source = try await sessionForRequest()
        guard shelf === collection else { throw CancellationError() }
        let url = try await source.stream(for: episode)
        try Task.checkCancellation()
        guard shelf === collection else { throw CancellationError() }
        try shelf.prepareStaging()
        let audioFile = try await EpisodeAudio.download(from: url, directory: shelf.stagingDirectory) { fraction in
            download.update(fraction)
        }
        defer { try? FileManager.default.removeItem(at: audioFile) }
        guard shelf === collection else { throw CancellationError() }
        try Task.checkCancellation()
        let current = session.withCurrentAccess(episode)
        guard hasAccess(to: current) else { throw LibraryError.locked }
        try shelf.install(audioFile, episode: current, show: show(for: episode), extension: audioFile.pathExtension)
    }

    func refresh(quietIfCached: Bool = false) async {
        guard !busy, changing.isEmpty, updatingPlayed.isEmpty else { return }
        let generation = identityGeneration
        do { _ = try await reloadSession() }
        catch {
            guard generation == identityGeneration else { return }
            #if os(watchOS)
            if quietIfCached { return }
            #endif
            let hasOfflineContent = !savedEpisodes.isEmpty || !collection.downloaded.isEmpty
            if !Task.isCancelled && !(quietIfCached && (ready || hasOfflineContent)) { message = LibraryError.message(for: error) }
        }
    }

    func sessionForRequest() async throws -> StudioSession {
        try Task.checkCancellation()
        if session.isAvailable { return session }
        return try await reloadSession()
    }

    func reportExpiredSession(_ source: StudioSession) {
        if source === session, isSignedIn { needsReauthentication = true }
    }

    func useCredential(_ credential: StudioCredential) async throws -> String {
        let generation = identityGeneration
        var verified = try await StudioSession().validateMember(credential)
        guard generation == identityGeneration else { throw CancellationError() }
        let sessionID = UUID().uuidString
        verified.sessionID = sessionID
        verified.replacesSession = knownCloudSession
        verified.cloudAccount = knownCloudAccount
        guard let member = verified.accountID else { throw LibraryError.expired }
        if let cloud = knownCloudAccount {
            verified.libraryAccount = cloud
            verified.storageKey = try claimLibrary(member: member, cloud: cloud)
        } else { verified.storageKey = try localStorageKey(for: member) }
        try install(verified)
        scheduleCloud?()
        return sessionID
    }

    private func localStorageKey(for member: String) throws -> String {
        guard let store else { throw LibraryError.unavailable }
        if let key = try store.get(String.self, "localStorage", member) { return key }
        let key = UUID().uuidString
        try store.put(key, "localStorage", member)
        return key
    }

    func stagePublication(_ credential: StudioCredential) throws {
        try credential.save()
        currentCredential = credential
    }

    func bind(_ credential: StudioCredential, to cloud: String) throws {
        guard let member = credential.accountID else { throw LibraryError.unavailable }
        var bound = credential
        bound.cloudAccount = cloud
        bound.joinedCloud = true
        bound.replacesSession = nil
        bound.publicationBase = nil
        bound.libraryAccount = cloud
        bound.storageKey = try claimLibrary(member: member, cloud: cloud)
        try install(bound)
    }

    func attachLocalLibrary(to cloud: String) throws {
        guard var local = currentCredential, let member = local.accountID, local.libraryAccount == nil else { return }
        local.libraryAccount = cloud
        local.cloudAccount = cloud
        local.storageKey = try claimLibrary(member: member, cloud: cloud)
        try install(local)
    }

    private func claimLibrary(member: String, cloud: String) throws -> String {
        guard let store else { throw LibraryError.unavailable }
        let localKey = try store.get(String.self, "localStorage", member)
        return try store.transaction {
            let scope = "storage/" + cloud
            let key = try store.get(String.self, scope, member) ?? localKey ?? UUID().uuidString
            if let localKey, key != localKey {
                let local = collection.account == localKey ? collection : EpisodeCollection(account: localKey)
                try EpisodeCollection(account: key).importDownloads(from: local, freeOnly: false)
            }
            try store.put(key, scope, member)
            for local in try store.all(CloudEntry.self, "entries/local") where local.member == member {
                let target = "entries/" + cloud
                var combined = try store.get(CloudEntry.self, target, local.name) ?? local
                combined.value.merge(local.value)
                if let mark = local.studioMark, combined.value.winner?.action.playback == local.value.winner?.action.playback {
                    combined.studioMark = mark
                }
                combined.dirty = true
                try store.put(combined, target, local.name)
                try store.remove("entries/local", local.name)
            }
            try store.remove("localStorage", member)
            return key
        }
    }

    private func install(_ credential: StudioCredential) throws {
        try finishCleanup()
        try credential.save()
        if storageOwner != credential.storageOwner { leavingOwner?() }
        resetIdentity(to: credential)
        try loadEntries()
        for entry in entries.values where entry.value.winner?.action.playback != nil { progressChanged?(entry) }
        Task { await refresh(quietIfCached: true) }
    }

    var signOutMessage: String {
        if currentCredential?.joinedCloud == true || currentCredential?.publicationBase != nil {
            return AppLocalization.string("You’ll sign out on all connected devices. Downloaded episodes will be removed. Bookmarks and listening positions will be kept.")
        }
        return AppLocalization.string("You’ll sign out on this device. Downloaded episodes will be removed. Bookmarks and listening positions will be kept.")
    }

    func signOut() throws {
        try endSession(publish: true)
    }

    func endSession(publish: Bool, retireSession: Bool = true) throws {
        guard let store, let credential = currentCredential, let id = credential.sessionID,
              let owner = credential.storageOwner, let member = credential.accountID else { throw LibraryError.unavailable }
        try store.recordLogout(session: id, storage: owner, member: member, scope: dataScope,
                               publishTo: publish ? credential.cloudAccount : nil, publicationBase: credential.publicationBase, retireSession: retireSession, final: finalPlayback?())
        closeLocalSession()
        if publish { scheduleCloud?() }
        retryLocalCleanup()
        Task { await refresh(quietIfCached: true) }
    }

    private func closeLocalSession() {
        stopPlayback?()
        cancelWatchDownloads?()
        resetIdentity(to: nil)
        do { try loadEntries() } catch { message = LibraryError.message(for: error) }
        for entry in entries.values { progressChanged?(entry) }
    }

    func confirmCloudAccount(_ owner: String?) throws {
        cloudIdentity = .verified(owner)
        // The Keychain may have unlocked after launch while the catalog was loading.
        let credential = currentCredential ?? (try? StudioCredential.saved())
        if let previous = credential?.cloudAccount, previous != owner { leaveCloudAccount(previous) }
        try selectGuestLibrary(cloud: owner)
    }

    func leaveCloudAccount(_ previous: String) {
        // A locked Keychain or failed journal write must not reopen this owner on refresh or launch.
        if let currentCredential, currentCredential.cloudAccount != previous { return }
        var departures = Set(UserDefaults.standard.stringArray(forKey: departedOwnersKey) ?? [])
        departures.insert(previous)
        UserDefaults.standard.set(Array(departures), forKey: departedOwnersKey)
        if currentCredential != nil {
            do {
                try endSession(publish: false, retireSession: false)
                return
            } catch { closeLocalSession() }
        } else if sessionLoad != nil { closeLocalSession() }
        retryLocalCleanup()
    }

    func retryLocalCleanup() {
        do { try finishCleanup() }
        catch { message = LibraryError.message(for: error) }
    }

    private func finishCleanup() throws {
        cleanupNeedsRetry = true
        guard let store else { throw LibraryError.unavailable }
        let departures = UserDefaults.standard.stringArray(forKey: departedOwnersKey) ?? []
        if !departures.isEmpty || currentCredential == nil {
            if let saved = try StudioCredential.saved(), let ownerID = saved.cloudAccount,
               departures.contains(ownerID) || cloudIdentity.excludes(ownerID),
               let id = saved.sessionID, let owner = saved.storageOwner,
               try store.get(CloudStore.Cleanup.self, "cleanup", id) == nil {
                try store.put(CloudStore.Cleanup(session: id, storage: owner), "cleanup", id)
            }
            if !departures.isEmpty { UserDefaults.standard.removeObject(forKey: departedOwnersKey) }
        }
        try store.finishCleanup { job in
            if try StudioCredential.saved()?.sessionID == job.session { try StudioCredential.removeForSignOut() }
            try EpisodeCollection(account: job.storage).purgeDownloads()
            UserDefaults.standard.removeObject(forKey: "watch.download.requests.account." + job.storage)
            UserDefaults.standard.removeObject(forKey: "playbackSession.v1.account." + job.storage)
            UserDefaults.standard.removeObject(forKey: "lastScreen.v1.account." + job.storage)
            #if os(watchOS)
            try WatchCatalogCache(account: job.storage).clear()
            #endif
        }
        cleanupNeedsRetry = false
    }

    private func resetIdentity(to credential: StudioCredential?) {
        identityGeneration = UUID()
        needsReauthentication = false
        for task in downloads.values { task.cancel() }
        downloads.removeAll()
        sessionLoad?.cancel()
        sessionLoad = nil
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        session = StudioSession()
        #if os(iOS)
        premieres.cancel()
        premieres = PremiereBatch(selections: [], cached: PremiereCache())
        #endif
        homeItems = [:]
        missingHomeItems = []
        if storageOwner != credential?.storageOwner || currentCredential?.sessionID != credential?.sessionID {
            collection = credential?.accountID == nil ? guestCollection : EpisodeCollection(account: credential?.storageOwner)
        }
        currentCredential = credential
        entries = [:]
        savedEpisodeCount = 0
        unavailableIDs = []
        ready = false
        shows = []
        message = nil
        changing.removeAll()
        updatingPlayed.removeAll()
        episodes.removeAll()
        feed = []
        subscriptions.removeAll()
        serverPlayed = Self.cachedPlayed(for: storageOwner)
        // On iPhone the shows come from the public home page.
        // Keep them visible while a guest session is being established.
        #if os(watchOS)
        pageLoad?.cancel()
        pageLoad = nil
        watchPage = nil
        showsLoaded = false
        subscriptionsLoaded = false
        cachedHome = nil
        shows = []
        ready = false
        cachedArchives.removeAll()
        restoreWatchCatalog()
        #endif
        ownerChanged?()
    }

    private func reloadSession() async throws -> StudioSession {
        if let sessionLoad { return try await sessionLoad.value }
        let generation = identityGeneration
        let load = Task {
            defer { if generation == identityGeneration { sessionLoad = nil } }
            let candidate = StudioSession()
            try finishCleanup()
            let saved = try StudioCredential.saved()
            let active = saved.flatMap { $0.signedIn && $0.sessionID == nil ? nil : $0 }
            let played: [String]
            #if os(iOS)
            let catalog: Catalog
            #endif
            do {
                #if os(watchOS)
                played = try await candidate.startSession(using: active)
                #else
                catalog = try await candidate.catalog(using: active)
                played = catalog.played
                #endif
            } catch LibraryError.expired {
                if active?.signedIn == true, generation == identityGeneration { needsReauthentication = true }
                throw LibraryError.expired
            }
            #if os(iOS)
            let selections = candidate.home.selections
            let cached = selections.isEmpty ? PremiereCache() : await PremiereCache.Disk.shared.read()
            #endif
            try Task.checkCancellation()
            guard generation == identityGeneration else { throw CancellationError() }
            if let credential = candidate.credential, credential != saved { try credential.save() }
            for task in pending.values { task.cancel() }
            pending.removeAll()
            needsReauthentication = false
            session = candidate
            missingHomeItems = []
            #if os(iOS)
            episodes.removeAll()
            #endif
            let changedOwner = storageOwner != (candidate.credential?.storageOwner ?? guestLocation.storage)
            if changedOwner {
                collection = candidate.credential?.accountID == nil ? guestCollection : EpisodeCollection(account: candidate.credential?.storageOwner)
                serverPlayed = Self.cachedPlayed(for: candidate.credential?.storageOwner)
            }
            currentCredential = candidate.credential
            if changedOwner { try loadEntries() }
            do { try collection.updateAccess(candidate.withCurrentAccess) }
            catch { message = error.localizedDescription }
            #if os(watchOS)
            if changedOwner {
                episodes.removeAll()
                cachedArchives.removeAll()
                homeItems.removeAll()
            } else {
                episodes = episodes.mapValues { $0.map(candidate.withCurrentAccess) }
            }
            subscriptionsLoaded = false
            updateWatchAccess()
            #elseif os(iOS)
            premieres.cancel()
            homeItems = cached.items(for: candidate.home, currentAccess: candidate.withCurrentAccess)
            premieres = PremiereBatch(selections: selections, cached: cached)
            premieres.start(items: homeItems)
            shows = catalog.shows
            subscriptions = account == nil ? guestFollows : catalog.subscriptions
            #endif
            ready = true
            storePlayed(Set(played))
            rebuildFeed()
            if !legacyProgress.isEmpty { Task { try? await restoreLegacyProgress(using: candidate) } }
            return candidate
        }
        sessionLoad = load
        return try await load.value
    }

    func load(_ show: Show) async throws {
        #if os(watchOS)
        if !cachedArchives.contains(show.id), episodes[show.id] != nil { return }
        #else
        guard episodes[show.id] == nil else { return }
        #endif
        let source = try await sessionForRequest()
        try Task.checkCancellation()
        let task: Task<[Episode], Error>
        if let existing = pending[show.id] { task = existing }
        else {
            task = Task { try await source.episodes(for: show).sorted(by: Episode.precedes) }
            pending[show.id] = task
        }
        do {
            let rows = try await task.value
            guard source === session else { return }
            episodes[show.id] = rows
            #if os(watchOS)
            cachedArchives.remove(show.id)
            watchCache.store(rows.map(\.offlineMetadata), key: "show." + show.id)
            #endif
            pending[show.id] = nil
            rebuildFeed()
        } catch {
            if source === session {
                pending[show.id] = nil
                if error as? LibraryError == .removedResource {
                    setAvailability(Set(savedEpisodes.filter { $0.showID == show.id }.map(\.id)), removed: true)
                }
            }
            throw error
        }
    }

    func loadArchive() async throws {
        #if os(watchOS)
        let source = session
        let missing = followedShows.filter { episodes[$0.id] == nil || cachedArchives.contains($0.id) }
            .sorted { ($0.lastEpisode ?? 0) > ($1.lastEpisode ?? 0) }
        var shows = missing.makeIterator()
        var firstError: Error?
        try await withThrowingTaskGroup(of: Error?.self) { group in
            func enqueue(_ show: Show) {
                group.addTask { @MainActor in
                    try Task.checkCancellation()
                    guard self.session === source else { throw CancellationError() }
                    do { try await self.load(show); return nil }
                    catch is CancellationError { throw CancellationError() }
                    catch { return error }
                }
            }
            for _ in 0..<3 {
                if let show = shows.next() { enqueue(show) }
            }
            while let result = try await group.next() {
                try Task.checkCancellation()
                if firstError == nil { firstError = result }
                if let show = shows.next() { enqueue(show) }
            }
        }
        if let firstError { throw firstError }
        #else
        for show in shows where subscriptions[show.id] != nil {
            try Task.checkCancellation()
            try await load(show)
        }
        #endif
    }

    var archiveReady: Bool {
        shows.allSatisfy { subscriptions[$0.id] == nil || episodes[$0.id] != nil }
    }

    private static func cachedPlayed(for owner: String?) -> Set<String>? {
        guard let owner, let ids = UserDefaults.standard.stringArray(forKey: "studio.played." + owner) else { return nil }
        return Set(ids)
    }

    private func storePlayed(_ ids: Set<String>) {
        guard serverPlayed != ids else { return }
        serverPlayed = ids
        if let storageOwner { UserDefaults.standard.set(Array(ids), forKey: "studio.played." + storageOwner) }
    }

    func wasPlayed(_ episode: Episode) -> Bool {
        guard account != nil else { return episode.played }
        return serverPlayed?.contains(episode.id) ?? episode.played
    }

    func refreshPlayed(for owner: String) async throws -> StudioSession {
        #if os(watchOS)
        let starting = !session.isAvailable
        #endif
        let source = try await sessionForRequest()
        guard source.credential?.accountID == owner, account == owner else { throw CancellationError() }
        #if os(watchOS)
        if starting { return source } // The initial profile already included played IDs.
        #endif
        let state: (played: Set<String>, membership: StudioMembership?)
        do { state = try await source.memberState() }
        catch LibraryError.expired {
            reportExpiredSession(source)
            throw LibraryError.expired
        }
        try Task.checkCancellation()
        guard source === session else { throw CancellationError() }
        storePlayed(state.played)
        if state.membership != profile?.membership {
            // A change in Tribute can also change which episodes the catalog unlocks.
            return try await reloadSession()
        }
        return source
    }

    func updatePlayed(_ played: Bool, id: String, using source: StudioSession) async throws {
        try Task.checkCancellation()
        guard source === session, var ids = serverPlayed else { throw CancellationError() }
        guard ids.contains(id) != played else { return }
        updatingPlayed.insert(id)
        let generation = identityGeneration
        defer { if generation == identityGeneration { updatingPlayed.remove(id) } }
        try await source.setPlayed(played, id: id)
        guard source === session else { throw CancellationError() }
        if played { ids.insert(id) } else { ids.remove(id) }
        storePlayed(ids)
    }

    func toggle(_ show: Show) async {
        if account == nil {
            writeAction(LibraryAction(show: show, following: subscriptions[show.id] == nil))
            return
        }
        guard changing.isEmpty, !busy, !importingGuest else { return }
        changing.insert(show.id)
        let generation = identityGeneration
        defer { if generation == identityGeneration { changing.remove(show.id) } }
        let owner = account
        do {
            let source = try await sessionForRequest()
            guard account == owner else { throw LibraryError.expired }
            let old = subscriptions[show.id]
            let updated = try await source.setFollow(old == nil, show: show)
            guard source === session else { return }
            subscriptions = updated
            #if os(watchOS)
            subscriptionsLoaded = true
            cacheWatchShows()
            #endif
            rebuildFeed()
        } catch {
            if generation == identityGeneration { message = AppLocalization.string("Couldn’t update your followed shows. Refresh the catalog and try again.") }
        }
    }

    private func rebuildFeed() {
        var ids = Set<String>()
        feed = episodes.filter { subscriptions[$0.key] != nil }
            .flatMap(\.value).filter { ids.insert($0.id).inserted }.sorted(by: Episode.precedes)
    }
}

private extension PodcastLibrary {
    struct LegacyProgress: Codable {
        let mode: ListeningAction
        let seconds: Double
    }

    func restoreLegacyProgress(using source: StudioSession) async throws {
        guard let store else { throw LibraryError.unavailable }
        let key = guestLocation.storage ?? "guest"
        for (id, progress) in legacyProgress {
            let episode: Episode?
            do { episode = try await source.episode(id: id) }
            catch LibraryError.removedResource { episode = nil }
            guard source === session, key == (guestLocation.storage ?? "guest") else { throw CancellationError() }
            let name = CloudEntry.name(member: CloudEntry.guest, episode: id, bookmark: false)
            let scope = guestLocation.scope
            if let episode, !episode.locked, episode.access == nil, guestEntries[name] == nil {
                let action = LibraryAction(episode: episode, playback: progress.mode, seconds: progress.seconds)
                let entry = try store.write(action, member: CloudEntry.guest, scope: "entries/" + scope, time: 0)
                apply(entry, scope: scope)
                queueCloudEntry?(entry, scope)
            }
            legacyProgress[id] = nil
            try store.put(legacyProgress, "guestLegacyProgress", key)
        }
    }

    func loadGuestLibrary() throws {
        guard let store else { throw LibraryError.unavailable }
        let scope = "entries/" + guestLocation.scope
        let shelf = guestCollection
        if let error = shelf.loadError { throw error }
        let legacyKey = guestLocation.storage ?? "guest"
        if try store.get(Bool.self, "guestMigration", legacyKey) != true {
            try store.transaction {
                for episode in shelf.saved {
                    let action = LibraryAction(episode: episode, bookmark: true, show: shelf.cachedShow(episode.showID))
                    _ = try store.write(action, member: CloudEntry.guest, scope: scope, time: 0)
                }
                let owner = guestLocation.storage.map { "account." + $0 } ?? "guest"
                if let data = UserDefaults.standard.data(forKey: "listening.v1." + owner) {
                    let history = try JSONDecoder().decode(ListeningHistory.self, from: data)
                    var unresolved = [String: LegacyProgress]()
                    for id in Set(history.positions.keys).union(history.pendingMarks.keys) {
                        let mode: ListeningAction = history.positions[id] != nil ? .position : (history.pendingMarks[id] == true ? .finished : .reset)
                        let progress = LegacyProgress(mode: mode, seconds: history.positions[id] ?? 0)
                        if let episode = history.resumeEpisodes?[id] ?? (shelf.saved + shelf.downloaded).first(where: { $0.id == id }) {
                            if !episode.locked {
                                _ = try store.write(LibraryAction(episode: episode, playback: mode, seconds: progress.seconds),
                                                    member: CloudEntry.guest, scope: scope, time: 0)
                            }
                        } else { unresolved[id] = progress }
                    }
                    try store.put(unresolved, "guestLegacyProgress", legacyKey)
                }
                try store.put(true, "guestMigration", legacyKey)
            }
        }
        legacyProgress = try store.get([String: LegacyProgress].self, "guestLegacyProgress", legacyKey) ?? [:]
        let rows = try store.all(CloudEntry.self, scope).filter { $0.member == CloudEntry.guest }
        guestEntries = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })
    }

    func selectGuestLibrary(cloud: String?) throws {
        guard cloud != guestLocation.cloud else { return }
        guard let store else { throw LibraryError.unavailable }
        let existing = try cloud.flatMap { try store.get(GuestLocation.self, "guestOwners", $0) }
        if account == nil, guestLocation.cloud != nil || existing != nil && existing?.storage != guestLocation.storage { leavingOwner?() }
        let old = guestLocation
        let location = try store.transaction {
            var next = GuestLocation(cloud: cloud, storage: UUID().uuidString)
            if let cloud {
                if let existing { next = existing }
                else if old.cloud == nil { next.storage = old.storage }
                if old.cloud == nil {
                    for entry in guestEntries.values {
                        var merged = try store.get(CloudEntry.self, "entries/" + cloud, entry.name) ?? entry
                        merged.value.merge(entry.value)
                        merged.dirty = true
                        try store.put(merged, "entries/" + cloud, merged.name)
                        try store.remove("entries/local", entry.name)
                    }
                    if next.storage != old.storage {
                        try EpisodeCollection(account: next.storage).importDownloads(from: guestCollection)
                    }
                }
                try store.put(next, "guestOwners", cloud)
            }
            try store.put(next, "guest", "location")
            return next
        }
        guestLocation = location
        if old.storage != location.storage { guestCollection = EpisodeCollection(account: location.storage) }
        try loadGuestLibrary()
        if account == nil {
            if old.storage != location.storage {
                resetIdentity(to: nil)
                Task { await refresh(quietIfCached: true) }
            }
            collection = guestCollection
            try loadEntries()
            ownerChanged?()
            for entry in entries.values { progressChanged?(entry) }
        }
    }
}

extension PodcastLibrary {
    func importGuestLibrary() async {
        guard !importingGuest, let member = account, let store else { return }
        let sessionID = currentCredential?.sessionID
        let guest = guestCollection
        importingGuest = true
        defer { importingGuest = false }
        do {
            try collection.importDownloads(from: guest)
            if !legacyProgress.isEmpty {
                try await restoreLegacyProgress(using: sessionForRequest())
            }
            // Commit offline changes before follows, which require the Studio service.
            let pending = guestEntries.values.sorted { lhs, rhs in
                lhs.value.winner?.action.following == nil && rhs.value.winner?.action.following != nil
            }
            for entry in pending {
                guard let revision = entry.value.winner, revision.action.canTransfer else { continue }
                guard member == account, currentCredential?.sessionID == sessionID, guestCollection === guest else { throw CancellationError() }
                let action = revision.action
                if action.following == true, let show = action.show {
                    let source = try await sessionForRequest()
                    guard account == member, currentCredential?.sessionID == sessionID, guestCollection === guest,
                          guestEntries[entry.name]?.value.winner?.id == revision.id else { throw CancellationError() }
                    let updated: [String: String]
                    do { updated = try await source.setFollow(true, show: show) }
                    catch LibraryError.unavailable {
                        guard source === session else { throw CancellationError() }
                        message = AppLocalization.string("Couldn’t confirm that you follow “\(show.name)”. You can retry the transfer from your profile.")
                        return
                    }
                    guard source === session else { throw CancellationError() }
                    subscriptions = updated
                    rebuildFeed()
                }
                guard account == member, currentCredential?.sessionID == sessionID, guestCollection === guest,
                      guestEntries[entry.name]?.value.winner?.id == revision.id else { throw CancellationError() }
                let guestScope = guestLocation.scope
                guard let changes = try store.transferGuestEntry(entry, from: guestScope, to: member, scope: dataScope) else { continue }
                if let imported = changes.imported {
                    apply(imported, scope: dataScope)
                    queueCloudEntry?(imported, dataScope)
                }
                apply(changes.receipt, scope: guestScope)
                queueCloudEntry?(changes.receipt, guestScope)
            }
            scheduleCloud?()
        } catch is CancellationError { }
        catch { message = LibraryError.message(for: error) }
    }
}
