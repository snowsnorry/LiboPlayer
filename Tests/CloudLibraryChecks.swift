import Foundation

@main
enum CloudLibraryChecks {
    static let episode = Episode(id: "e", showID: "show", name: "One", published: 1, duration: 100, locked: false, played: false, artwork: nil)
    static func bookmark(_ value: Bool) -> LibraryAction { LibraryAction(episode: episode, bookmark: value) }
    static func progress(_ seconds: Double) -> LibraryAction { LibraryAction(episode: episode, playback: .position, seconds: seconds) }

    @MainActor static func checkMissedZoneChanges(in root: URL) throws {
        let owner = "apple-a"
        let scope = "entries/" + owner
        let phone = try CloudStore(url: root.appending(component: "zone-phone.sqlite"))
        let watchURL = root.appending(component: "zone-watch.sqlite")
        let watch = try CloudStore(url: watchURL)
        try watch.put("already checked the database", "engine", owner)
        let initialToken = try watch.get(Data.self, CloudStore.libraryZoneToken, owner)
        precondition(initialToken == nil)

        let checkpoint = try phone.write(progress(25), member: "studio", scope: scope)
        let first = Data([1]), second = Data([2])
        let received = try watch.receiveLibraryPage([checkpoint], token: first, owner: owner)
        precondition(received.first?.value.winner?.action.seconds == 25)
        let finished = try phone.write(LibraryAction(episode: episode, playback: .finished), member: "studio", scope: scope)
        let saved = try phone.write(bookmark(true), member: "studio", scope: scope)
        // A failure on the second row cannot acknowledge the page or expose a partial update.
        try watch.put("invalid row", scope, saved.name)
        do {
            _ = try watch.receiveLibraryPage([finished, saved], token: second, owner: owner)
            preconditionFailure("Expected an unreadable local entry")
        } catch is DecodingError {}
        let reopened = try CloudStore(url: watchURL)
        let retryFrom = try reopened.get(Data.self, CloudStore.libraryZoneToken, owner)
        let beforeRetry = try reopened.get(CloudEntry.self, scope, checkpoint.name)
        precondition(retryFrom == first && beforeRetry?.value == checkpoint.value)
        try reopened.remove(scope, saved.name)
        _ = try reopened.receiveLibraryPage([finished, saved], token: second, owner: owner)
        let replayed = try reopened.receiveLibraryPage([finished, saved], token: second, owner: owner)
        precondition(replayed.first?.isFinished(serverPlayed: false) == true && replayed.allSatisfy { !$0.dirty })
        let finalToken = try reopened.get(Data.self, CloudStore.libraryZoneToken, owner)
        let otherToken = try reopened.get(Data.self, CloudStore.libraryZoneToken, "apple-b")
        precondition(finalToken == second && otherToken == nil)
    }

    @MainActor static func main() throws {
        // Existing records must remain addressable by the same lowercase SHA-256 names.
        precondition(CloudEntry.name(member: "studio", episode: "e", bookmark: false)
                     == "2678d86e557d07414e81e5b8a11171cbd65acb1cab5bc7e363e8ad8e1917bba0")
        precondition(CloudEntry.name(member: "studio", episode: "e", bookmark: true)
                     == "1f66ac54d6c3a853101bc500b9d41e67a275df78e00da4fe1c4c5e82b3d696fb")
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try checkMissedZoneChanges(in: root)
        var a = LibraryRegister()
        a.write(bookmark(true), device: "a")
        var b = a
        var c = a
        b.write(bookmark(false), device: "b")
        c.write(bookmark(true), device: "c")
        for order in [[a,b,c], [a,c,b], [b,a,c], [b,c,a], [c,a,b], [c,b,a]] {
            var merged = LibraryRegister()
            for item in order + order { merged.merge(item) }
            precondition(merged.winner?.action.bookmark == false && merged.frontier.count == 2)
            merged.write(bookmark(true), device: "c")
            merged.merge(b)
            precondition(merged.winner?.action.bookmark == true && merged.frontier.count == 1)
        }
        let early = LibraryRevision(id: "z", time: 100, clock: ["a": 1], action: progress(80))
        let later = LibraryRevision(id: "a", time: 200, clock: ["b": 1], action: progress(10))
        let tie = LibraryRevision(id: "b", time: 200, clock: ["c": 1], action: progress(5))
        var pauses = LibraryRegister(frontier: [early])
        pauses.merge(LibraryRegister(frontier: [later]))
        pauses.merge(LibraryRegister(frontier: [tie]))
        precondition(pauses.winner?.action.seconds == 5)
        let clockMovedBack = LibraryRevision(id: "rewind", time: 1, clock: ["a": 2, "b": 1, "c": 1], action: progress(2))
        pauses.merge(LibraryRegister(frontier: [clockMovedBack]))
        precondition(pauses.frontier == [clockMovedBack])
        let url = root.appending(component: "one.sqlite")
        let writer = try CloudStore(url: url)
        let account = "entries/apple-a"
        let first = try writer.transaction { try writer.write(progress(80), member: "studio", scope: account) }
        let newer = try writer.transaction { try writer.write(progress(10), member: "studio", scope: account) }
        let offline = try CloudStore(url: url)
        precondition(offline.device == writer.device)
        let copied = root.appending(component: "restored.sqlite")
        try FileManager.default.copyItem(at: url, to: copied)
        let restoredDevice = try CloudStore(url: copied)
        precondition(restoredDevice.device != writer.device)
        let restored = try offline.get(CloudEntry.self, account, first.name)
        precondition(restored?.dirty == true && restored?.value == newer.value)
        let lateAck = try offline.receive(first, scope: account)
        precondition(lateAck.dirty && lateAck.value.winner?.action.seconds == 10)
        let acknowledged = try offline.receive(newer, scope: account)
        precondition(!acknowledged.dirty)
        // The watch still has its checkpoint when Studio reports completion on the phone.
        precondition(!acknowledged.isFinished(serverPlayed: false))
        precondition(acknowledged.isFinished(serverPlayed: true))
        let seek = try restoredDevice.write(progress(15), member: "studio", scope: account, serverPlayed: true)
        precondition(seek.studioMark?.played == false && !seek.isFinished(serverPlayed: true))
        let phone = try CloudStore(url: root.appending(component: "phone.sqlite"))
        _ = try phone.receive(acknowledged, scope: account)
        let completion = try phone.write(LibraryAction(episode: episode, playback: .finished), member: "studio", scope: account)
        let watchCompletion = try offline.receive(completion, scope: account)
        precondition(watchCompletion.isFinished(serverPlayed: false))
        // A deliberate replay wins even before Studio acknowledges the unplayed mark.
        _ = try offline.write(LibraryAction(episode: episode, playback: .replay), member: "studio", scope: account)
        let replayPosition = try offline.write(progress(12), member: "studio", scope: account, serverPlayed: true)
        precondition(!replayPosition.isFinished(serverPlayed: true) && replayPosition.studioMark?.played == false)
        let foreign = try offline.all(CloudEntry.self, "entries/apple-b")
        precondition(foreign.isEmpty)
        enum SimulatedCrash: Error { case rollback }
        do {
            try writer.transaction {
                _ = try writer.write(bookmark(true), member: "studio", scope: account)
                try writer.put("old", "logout/apple-a", "old")
                throw SimulatedCrash.rollback
            }
        } catch SimulatedCrash.rollback {}
        let afterCrash = try offline.all(CloudEntry.self, account)
        let commands = try offline.all(String.self, "logout/apple-a")
        precondition(afterCrash.count == 1 && commands.isEmpty)
        for action in [ListeningAction.finished, .reset, .replay] {
            _ = try writer.write(LibraryAction(episode: episode, playback: action), member: "studio", scope: account)
            let current = try writer.receive(first, scope: account)
            precondition(current.value.winner?.action.playback == action)
        }
        let guestScope = "entries/apple-guest"
        let liked = try writer.write(LibraryAction(show: Show(id: episode.showID, name: "Show", artwork: nil), following: true),
                                     member: CloudEntry.guest, scope: guestScope)
        let encoded = try liked.encodedRegister()
        let decoded = try CloudEntry.decodeRegister(encoded, member: CloudEntry.guest)
        let legacy = try JSONDecoder().decode(LibraryRegister.self, from: encoded)
        precondition(decoded == liked.value && legacy.winner == nil)
        let saved = try writer.write(bookmark(true), member: CloudEntry.guest, scope: guestScope)
        let consumed = try writer.transferGuestEntry(saved, from: "apple-guest", to: "member", scope: "apple-guest")
        precondition(consumed?.imported?.value.winner?.action.bookmark == true)
        let retry = try writer.transferGuestEntry(saved, from: "apple-guest", to: "other-member", scope: "apple-guest")
        precondition(retry == nil)
        let delayed = try writer.receive(saved, scope: guestScope)
        precondition(delayed.value.winner?.action.canTransfer == false)
        _ = try writer.write(progress(10), member: "member", scope: guestScope, time: 20)
        let older = try writer.write(progress(90), member: CloudEntry.guest, scope: guestScope, time: 10)
        precondition(!older.isFinished(serverPlayed: true))
        let preserved = try writer.transferGuestEntry(older, from: "apple-guest", to: "member", scope: "apple-guest")
        precondition(preserved != nil && preserved?.imported == nil)
        let finished = try writer.write(LibraryAction(episode: episode, playback: .finished), member: CloudEntry.guest, scope: guestScope, time: 30)
        let transferred = try writer.transferGuestEntry(finished, from: "apple-guest", to: "member", scope: "apple-guest")
        precondition(transferred?.imported?.studioMark?.played == true && transferred?.imported?.value.winner?.time == 30)
        let credential = StudioCredential(token: "synthetic", signedIn: true, accountID: "studio", sessionID: "old")
        func decision(_ local: StudioCredential?, _ id: String?, _ active: Bool, tag: String? = "r1") -> StudioCredential.CloudDecision {
            StudioCredential.cloudDecision(local: local, owner: "apple-a", currentID: id, active: active, changeTag: tag)
        }
        precondition(decision(credential, nil, false, tag: nil) == .publish)
        precondition(decision(credential, "different", true) == .followCloud)
        precondition(decision(credential, "old", true) == .join)
        precondition(decision(credential, "old", false) == .ended)
        var explicit = credential
        explicit.cloudAccount = "apple-a"
        explicit.replacesSession = "previous"
        precondition(decision(explicit, "previous", true) == .publish)
        explicit.publicationBase = "r1"
        precondition(decision(explicit, "winner", true, tag: "r2") == .followCloud)
        precondition(decision(explicit, "winner", false, tag: "r3") == .idle)
        explicit.joinedCloud = true
        precondition(decision(explicit, "old", false) == .ended)
        precondition(decision(nil, "old", true) == .followCloud)
        for aOnline in [false, true] {
            for bOnline in [false, true] {
                for bFirst in [false, true] {
                    let scenario = root.appending(component: UUID().uuidString)
                    let aURL = scenario.appending(component: "a.sqlite")
                    let deviceA = try CloudStore(url: aURL)
                    let deviceB = try CloudStore(url: scenario.appending(component: "b.sqlite"))
                    let cloud = try CloudStore(url: scenario.appending(component: "server.sqlite"))
                    let scope = "entries/apple-a"
                    let firstChange = try deviceA.write(bookmark(true), member: "studio", scope: scope)
                    let other = Episode(id: "other", showID: episode.showID, name: "Other", published: 1, duration: 100,
                                    locked: false, played: false, artwork: nil)
                    _ = try deviceB.write(LibraryAction(episode: other, playback: .position, seconds: 45), member: "studio", scope: scope)
                    if aOnline { _ = try cloud.receive(firstChange, scope: scope) }
                    try deviceA.recordLogout(session: "old", storage: "storage-a", member: "studio", scope: "apple-a",
                                             publishTo: "apple-a", final: progress(35))
                    let relaunched = try CloudStore(url: aURL)
                    let cleanup = try relaunched.all(CloudStore.Cleanup.self, "cleanup")
                    precondition(cleanup.map(\.session) == ["old"])
                    let intents = try relaunched.all(CloudStore.LogoutIntent.self, "logout/apple-a")
                    let logout = intents[0]
                    precondition(logout.mutation(current: "new", active: true, changeTag: "n") == .none)
                    var active = true
                    if aOnline { active = false }
                    func deliver(_ source: CloudStore) throws {
                        for value in try source.all(CloudEntry.self, scope) {
                            _ = try cloud.receive(value, scope: scope)
                        }
                    }
                    if bOnline { try deliver(deviceB) }
                    if bFirst { try deliver(deviceB) }
                    if logout.mutation(current: "old", active: active, changeTag: "r1") == .end { active = false }
                    precondition(!active)
                    _ = try deviceB.write(bookmark(false), member: "studio", scope: scope)
                    try deviceB.recordLogout(session: "old", storage: "storage-b", member: "studio", scope: "apple-a", publishTo: nil, final: nil)
                    try deliver(relaunched)
                    try deliver(deviceB)
                    try deliver(relaunched)
                    let merged = try cloud.all(CloudEntry.self, scope)
                    precondition(merged.count == 3)
                    precondition(merged.first { $0.name == firstChange.name }?.value.winner?.action.bookmark == false)
                    for value in merged {
                        let lhs = try relaunched.receive(value, scope: scope)
                        let rhs = try deviceB.receive(value, scope: scope)
                        precondition(lhs.value == rhs.value)
                    }
                }
            }
        }
        try writer.recordLogout(session: "cloud-switch", storage: "one", member: "studio", scope: "apple-a",
                                publishTo: nil, retireSession: false, final: nil)
        let ended = try writer.get(Bool.self, "ended", "cloud-switch")
        precondition(ended == nil)
        try writer.recordLogout(session: "logout", storage: "two", member: "studio", scope: "apple-b",
                                publishTo: "apple-b", final: nil)
        do {
            try writer.finishCleanup { job in
                if job.session == "logout" { throw CocoaError(.fileWriteNoPermission) }
            }
            preconditionFailure("Failed cleanup must remain pending")
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
        let pendingCleanup = try offline.all(CloudStore.Cleanup.self, "cleanup")
        precondition(pendingCleanup.map(\.session) == ["logout"])
        let pendingLogout = try offline.all(CloudStore.LogoutIntent.self, "logout/apple-b")
        precondition(pendingLogout.first?.mutation(current: "logout", active: true, changeTag: "r1") == .end)
        try offline.remove("logout/apple-b", "logout")
        try offline.finishCleanup { _ in }
        let cleaned = try writer.all(CloudStore.Cleanup.self, "cleanup")
        precondition(cleaned.isEmpty)
        let inFlight = CloudStore.LogoutIntent(session: "candidate", publicationBase: "previous-tag")
        precondition(inFlight.mutation(current: "other", active: true, changeTag: "previous-tag") == .fence)
        precondition(inFlight.mutation(current: "new-login", active: true, changeTag: "new-tag") == .none)
        print("Cloud library convergence, offline persistence, stale acknowledgements, rollback and session conflict checks passed.")
    }
}
