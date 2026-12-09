import CloudKit
import Network
import Observation

@MainActor @Observable
final class CloudCoordinator: CKSyncEngineDelegate {
    static let containerID = "iCloud.app.olegphilippov.liboplayer"
    private let container = CKContainer(identifier: containerID)
    private let zone = CKRecordZone(zoneName: "LiboLibrary")
    private var sessionRecordID: CKRecord.ID { CKRecord.ID(recordName: "current", zoneID: zone.zoneID) }
    private let library: PodcastLibrary
    private var store: CloudStore? { library.store }
    private var database: CKDatabase { container.privateCloudDatabase }
    private var engine: CKSyncEngine?
    // Keep its account-change delegate alive while the generic notification is being resolved.
    private var engineAwaitingIdentity: CKSyncEngine?
    private(set) var account: String?
    private(set) var working = false
    private enum SyncStatus {
        case waiting, signedOut, retry, expired, waitingForToken, synced
        var text: String {
            switch self {
            case .waiting: AppLocalization.string("Waiting for iCloud.")
            case .signedOut: AppLocalization.string("iCloud is signed out.")
            case .retry: AppLocalization.string("iCloud sync is waiting. Try again.")
            case .expired: AppLocalization.string("Sign in with Telegram to confirm your account.")
            case .waitingForToken: AppLocalization.string("Waiting for the session in iCloud Keychain.")
            case .synced: AppLocalization.string("Library synced with iCloud.")
            }
        }
    }
    private var state = SyncStatus.waiting
    var status: String { library.needsReauthentication ? SyncStatus.expired.text : state.text }
    private var identityVersion = UUID()
    private var requested = false
    private var libraryFetchRequested = false
    private var identityObserver: NSObjectProtocol?
    private let monitor = NWPathMonitor()

    init(library: PodcastLibrary) {
        self.library = library
        library.scheduleCloud = { [weak self] in self?.synchronize() }
        library.queueCloudEntry = { [weak self] entry, scope in
            guard let self, scope == account else { return }
            engine?.state.add(pendingRecordZoneChanges: [.saveRecord(recordID(entry.name))])
        }
        identityObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.invalidateEngine(keepAccountObserver: true)
                self?.synchronize()
            }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied { Task { @MainActor in self?.synchronize() } }
        }
        monitor.start(queue: DispatchQueue(label: "LiboCloudNetwork"))
    }

    private func invalidateEngine(keepAccountObserver: Bool = false) {
        identityVersion = UUID()
        let old = engine
        engine = nil
        account = nil
        library.knownCloudSession = nil
        library.knownCloudAccount = nil
        if !keepAccountObserver { engineAwaitingIdentity = nil }
        if let old {
            if keepAccountObserver { engineAwaitingIdentity = old }
            Task { await old.cancelOperations() }
        }
    }

    func whileActive() async {
        synchronize()
        // Keychain delivery is independent of CloudKit and has no arrival callback.
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(state == .synced ? 60 : 30)) } catch { return }
            if state != .synced || library.cleanupNeedsRetry {
                synchronize()
            } else if !working {
                // Push delivery is opportunistic, including while the watch app stays open.
                libraryFetchRequested = true
                runPendingSync()
            }
        }
    }

    func synchronize() {
        requested = true
        runPendingSync()
    }

    private func runPendingSync() {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            while requested || libraryFetchRequested {
                let fullSync = requested
                requested = false
                libraryFetchRequested = false
                do {
                    if !fullSync, let engine, let account, let store {
                        try await fetchLibraryChanges(engine, owner: account, store: store)
                    } else { try await sync() }
                }
                catch is CancellationError { continue }
                catch LibraryError.expired { state = .expired }
                catch { state = .retry }
            }
        }
    }

    private func sync() async throws {
        library.retryLocalCleanup()
        let version = identityVersion
        let accountStatus = try await container.accountStatus()
        guard version == identityVersion else { throw CancellationError() }
        if accountStatus == .noAccount {
            invalidateEngine()
            try library.confirmCloudAccount(nil)
            state = .signedOut
            return
        }
        guard accountStatus == .available else { throw LibraryError.unavailable }
        let owner = try await container.userRecordID().recordName
        guard version == identityVersion else { throw CancellationError() }
        try library.confirmCloudAccount(owner)
        if account != owner || engine == nil {
            invalidateEngine()
            guard let store else { throw LibraryError.unavailable }
            account = owner
            let state: CKSyncEngine.State.Serialization?
            do { state = try store.get(CKSyncEngine.State.Serialization.self, "engine", owner) }
            catch is DecodingError {
                try store.remove("engine", owner)
                state = nil
            }
            let config = CKSyncEngine.Configuration(database: database, stateSerialization: state, delegate: self)
            engine = CKSyncEngine(config)
        }
        guard let engine, let store else { return }
        _ = try await database.save(zone)
        try ensure(engine)
        var sessionFailure: Error?
        do { try await reconcile(engine, owner: owner, store: store) }
        catch is CancellationError { throw CancellationError() }
        catch { sessionFailure = error }
        // Library delivery belongs to the owner, even after logout or Studio expiry.
        try ensure(engine)
        try await fetchLibraryChanges(engine, owner: owner, store: store)
        try ensure(engine)
        try schedulePending(owner, engine: engine)
        try await engine.sendChanges()
        try ensure(engine)
        if let sessionFailure { throw sessionFailure }
        if state != .waitingForToken {
            let unsent = try store.all(CloudEntry.self, "entries/" + owner).contains(where: \.dirty)
            state = unsent ? .retry : .synced
        }
    }

    private func ensure(_ source: CKSyncEngine) throws {
        guard engine === source else { throw CancellationError() }
    }

    private func fetchLibraryChanges(_ engine: CKSyncEngine, owner: String, store: CloudStore) async throws {
        // The engine also handles background pushes. Its database checkpoint can be
        // current while this device still lacks entries from the library zone.
        let saved = try store.get(Data.self, CloudStore.libraryZoneToken, owner)
        var token = saved.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        var restarted = false
        while true {
            do {
                let page = try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: token)
                try ensure(engine)
                let incoming = try page.modificationResultsByID.values.compactMap {
                    try libraryEntry(from: $0.get().record)
                }
                let data = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                for entry in try store.receiveLibraryPage(incoming, token: data, owner: owner) {
                    apply(entry, account: owner, source: engine)
                }
                if page.modificationResultsByID[sessionRecordID] != nil { requested = true }
                guard page.moreComing else { return }
                token = page.changeToken
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil && !restarted {
                try ensure(engine)
                try store.remove(CloudStore.libraryZoneToken, owner)
                token = nil
                restarted = true
            }
        }
    }

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zone.zoneID) }

    private func schedulePending(_ owner: String, engine: CKSyncEngine) throws {
        guard let store else { return }
        let changes = try store.all(CloudEntry.self, "entries/" + owner).filter(\.dirty)
        engine.state.add(pendingRecordZoneChanges: changes.map { .saveRecord(recordID($0.name)) })
    }

    private func readSession() async throws -> CKRecord {
        do { return try await database.record(for: sessionRecordID) }
        catch let e as CKError where e.code == .unknownItem { return CKRecord(recordType: "StudioSession", recordID: sessionRecordID) }
    }

    private func saveSession(_ record: CKRecord, engine: CKSyncEngine, owner: String) async throws {
        let user = try await container.userRecordID()
        try ensure(engine)
        guard user.recordName == owner else {
            invalidateEngine()
            try library.confirmCloudAccount(user.recordName)
            requested = true
            throw CancellationError()
        }
        do {
            let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
            guard let reply = result.saveResults[record.recordID] else { throw LibraryError.unavailable }
            _ = try reply.get()
        }
        catch let e as CKError where e.code == .serverRecordChanged {
            requested = true
            throw CancellationError()
        }
    }

    private func reconcile(_ engine: CKSyncEngine, owner: String, store: CloudStore) async throws {
        let generation = library.identityGeneration
        let record = try await readSession()
        try ensure(engine)
        guard generation == library.identityGeneration else { requested = true; throw CancellationError() }
        let id = record["sessionID"] as? String
        let active = record["active"] as? Int64 == 1
        let outstanding = try store.all(CloudStore.LogoutIntent.self, "logout/" + owner)
        // Apply the server-side logout before Keychain cleanup for any older session.
        let mutations = outstanding.map { $0.mutation(current: id, active: active, changeTag: record.recordChangeTag) }
        let changesSession = mutations.contains { $0 != .none }
        if changesSession {
            if mutations.contains(.end) { record["active"] = Int64(0) }
            record["mutation"] = UUID().uuidString
            try await saveSession(record, engine: engine, owner: owner)
            try ensure(engine)
            requested = true
        }
        for intent in outstanding {
            try StudioCredential.forgetSharedToken(intent.session)
            try store.remove("logout/" + owner, intent.session)
        }
        if changesSession { return }
        guard generation == library.identityGeneration else { requested = true; return }
        library.knownCloudAccount = owner
        library.knownCloudSession = id
        try library.attachLocalLibrary(to: owner)
        let local = library.currentCredential
        let decision = StudioCredential.cloudDecision(local: local, owner: owner, currentID: id, active: active, changeTag: record.recordChangeTag)
        switch decision {
        case .ended:
            try library.endSession(publish: false)
            return
        case .join:
            if let local, local.joinedCloud != true { try library.bind(local, to: owner) }
            state = .synced
            return
        case .publish:
            guard var candidate = local, let localID = candidate.sessionID, let member = candidate.accountID else { throw LibraryError.expired }
            candidate.cloudAccount = owner
            candidate.publicationBase = record.recordChangeTag ?? "new"
            try library.stagePublication(candidate)
            try candidate.shareToken(localID)
            record["sessionID"] = localID
            record["member"] = member
            record["mutation"] = localID
            record["active"] = Int64(1)
            try await saveSession(record, engine: engine, owner: owner)
            try ensure(engine)
            guard library.currentCredential?.sessionID == localID else { requested = true; return }
            try library.bind(candidate, to: owner)
            library.knownCloudSession = localID
            if let id { try StudioCredential.forgetSharedToken(id) }
            state = .synced
            return
        case .idle:
            if local?.publicationBase != nil, let obsolete = local?.sessionID { try StudioCredential.forgetSharedToken(obsolete) }
            state = .synced
            return
        case .followCloud:
            if local?.publicationBase != nil, let obsolete = local?.sessionID { try StudioCredential.forgetSharedToken(obsolete) }
        }
        guard let id, let member = record["member"] as? String else { throw LibraryError.unavailable }
        guard !(try store.get(Bool.self, "ended", id) ?? false) else { return }
        // A cloud-bound session displaced by another login also needs local
        // cleanup if it missed the intermediate sign-out while offline.
        if local?.joinedCloud == true && local?.sessionID != id {
            try library.endSession(publish: false)
        }
        guard let token = try StudioCredential.sharedToken(id) else {
            state = .waitingForToken
            return
        }
        let before = library.identityGeneration
        let candidate = StudioCredential(token: token, signedIn: true, accountID: member, sessionID: id, cloudAccount: owner, joinedCloud: true)
        let verified = try await StudioSession().validateMember(candidate)
        let latest = try await readSession()
        try ensure(engine)
        guard latest.recordChangeTag == record.recordChangeTag, before == library.identityGeneration else { requested = true; return }
        try library.bind(verified, to: owner)
        state = .synced
    }

    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await handle(event, source: syncEngine)
    }

    private func accountChanged(_ change: CKSyncEngine.Event.AccountChange.ChangeType) {
        if case .signIn(let user) = change, user.recordName == account { return }
        invalidateEngine()
        switch change {
        case .signOut(let previous), .switchAccounts(let previous, _):
            library.leaveCloudAccount(previous.recordName)
        default: break
        }
        synchronize()
    }

    private func handle(_ event: CKSyncEngine.Event, source: CKSyncEngine) {
        if case .accountChange(let change) = event {
            guard engine === source || engineAwaitingIdentity === source else { return }
            accountChanged(change.changeType)
            return
        }
        guard engine === source, let account, let store else { return }
        do {
            switch event {
            case .stateUpdate(let update):
                try store.put(update.stateSerialization, "engine", account)
            case .fetchedRecordZoneChanges(let changes):
                for modification in changes.modifications {
                    let record = modification.record
                    guard record.recordID.zoneID == zone.zoneID else { continue }
                    if record.recordID == sessionRecordID {
                        synchronize()
                    } else { try accept(record, account: account, source: source) }
                }
            case .sentRecordZoneChanges(let changes):
                for record in changes.savedRecords { try accept(record, account: account, source: source) }
                for failure in changes.failedRecordSaves {
                    if let server = failure.error.serverRecord { try accept(server, account: account, source: source) }
                    else if failure.error.code == .unknownItem || failure.error.code == .zoneNotFound {
                        let scope = "entries/" + account
                        if var entry = try store.get(CloudEntry.self, scope, failure.record.recordID.recordName) {
                            entry.systemFields = nil
                            entry.dirty = true
                            try store.put(entry, scope, entry.name)
                        }
                        if failure.error.code == .zoneNotFound { source.state.add(pendingDatabaseChanges: [.saveZone(zone)]) }
                        source.state.add(pendingRecordZoneChanges: [.saveRecord(failure.record.recordID)])
                    }
                }
            default: break
            }
        } catch {
            // An uncommitted fetch must be replayed, never advance its change token.
            invalidateEngine()
            try? store.remove("engine", account)
            state = .retry
        }
    }

    private func libraryEntry(from record: CKRecord) throws -> CloudEntry? {
        guard record.recordType == "LibraryEntry", let data = record["value"] as? Data,
              let member = record["member"] as? String else { return nil }
        let register = try CloudEntry.decodeRegister(data, member: member)
        guard let action = register.winner?.action,
              record.recordID == recordID(try action.recordName(member: member)) else { return nil }
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return CloudEntry(member: member, value: register, dirty: false, systemFields: coder.encodedData, name: record.recordID.recordName)
    }

    private func accept(_ record: CKRecord, account: String, source: CKSyncEngine) throws {
        guard let incoming = try libraryEntry(from: record), let store else { return }
        let result = try store.receive(incoming, scope: "entries/" + account)
        apply(result, account: account, source: source)
    }

    private func apply(_ entry: CloudEntry, account: String, source: CKSyncEngine) {
        library.apply(entry, scope: account)
        if entry.dirty { source.state.add(pendingRecordZoneChanges: [.saveRecord(recordID(entry.name))]) }
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await batch(context, source: syncEngine)
    }

    private func batch(_ context: CKSyncEngine.SendChangesContext, source: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard engine === source, let account, let store else { return nil }
        let pending = source.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        var records: [CKRecord] = []
        do {
            for change in pending.prefix(100) {
                guard case .saveRecord(let id) = change else { continue }
                guard let entry = try store.get(CloudEntry.self, "entries/" + account, id.recordName), entry.dirty else {
                    source.state.remove(pendingRecordZoneChanges: [change])
                    continue
                }
                var existing: CKRecord?
                if let data = entry.systemFields {
                    let coder = try NSKeyedUnarchiver(forReadingFrom: data)
                    coder.requiresSecureCoding = true
                    existing = CKRecord(coder: coder)
                    coder.finishDecoding()
                }
                let record = existing ?? CKRecord(recordType: "LibraryEntry", recordID: id)
                record["member"] = entry.member
                record["value"] = try entry.encodedRegister()
                records.append(record)
            }
        } catch { state = .retry; return nil }
        return records.isEmpty ? nil : .init(recordsToSave: records, recordIDsToDelete: [])
    }
}
