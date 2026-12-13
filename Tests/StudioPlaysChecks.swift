import Foundation

@main
struct StudioPlaysChecks {
    @MainActor static func main() async {
        let suite = "StudioPlaysChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func episode(_ id: String) -> Episode {
            Episode(id: id, showID: "show", name: id, published: 0, duration: 600,
                    locked: false, played: false, artwork: nil)
        }
        let a = episode("a"), b = episode("b")
        var plays = StudioPlays(defaults: defaults)
        plays.select(a)
        precondition(!plays.sample(position: 0, rate: 1))
        precondition(!plays.sample(position: 6, rate: 1) && !plays.hasPending)

        plays.useAccount(nil, guestOwner: "first")
        plays.select(a)
        precondition(!plays.sample(position: 40, rate: 1))
        precondition(!plays.sample(position: 42, rate: 0))
        precondition(plays.takeHistoryCheckpoint(for: a.id) == nil)
        precondition(!plays.sample(position: 140, rate: 2))
        precondition(plays.sample(position: 146, rate: 2) && !plays.hasPending)
        let started = plays.takeHistoryCheckpoint(for: a.id)
        precondition(started != nil && plays.takeHistoryCheckpoint(for: a.id) == nil)
        precondition(!plays.sample(position: 150, rate: 0))
        precondition(plays.takeHistoryCheckpoint(for: a.id) == started)
        precondition(!plays.sample(position: 175, rate: 0))
        precondition(plays.takeHistoryCheckpoint(for: a.id) == nil)
        plays.useAccount(nil, guestOwner: "second")
        plays.select(a)
        precondition(!plays.sample(position: 180, rate: 1))
        precondition(!plays.sample(position: 184, rate: 0))
        precondition(plays.takeHistoryCheckpoint(for: a.id) == nil)
        plays.useAccount(nil, guestOwner: "first")
        plays.select(a)
        precondition(!plays.sample(position: 150, rate: 1))
        precondition(!plays.sample(position: 151, rate: 0))
        precondition(plays.takeHistoryCheckpoint(for: a.id) == started && !plays.hasPending)

        // An existing Studio receipt must neither fabricate a history date nor cause another POST.
        let legacy = #"{"current":{"feed":"show","item":"a"},"listened":8,"pending":[]}"#
        defaults.set(Data(legacy.utf8), forKey: "studio.plays.v1.legacy")
        plays.useAccount("legacy")
        plays.select(a)
        precondition(!plays.sample(position: 100, rate: 1))
        precondition(!plays.sample(position: 104, rate: 1))
        precondition(plays.takeHistoryCheckpoint(for: a.id) == nil)
        precondition(plays.sample(position: 105, rate: 1))
        precondition(plays.takeHistoryCheckpoint(for: a.id) != nil && !plays.hasPending)

        plays.useAccount("one")
        plays.select(a)
        precondition(!plays.sample(position: 100, rate: 2))
        precondition(!plays.sample(position: 104, rate: 0)) // two seconds, then pause
        precondition(!plays.sample(position: 104, rate: 0))
        precondition(!plays.sample(position: 400, rate: 1)) // seek while paused
        precondition(!plays.sample(position: 401, rate: 0))
        plays.select(a) // retry on the original stream
        precondition(!plays.sample(position: 401, rate: 1))
        precondition(!plays.sample(position: 402.5, rate: 0.5))
        precondition(plays.sample(position: 402.75, rate: 0.5))
        precondition(!plays.sample(position: 500, rate: 1))
        await plays.flush { _, _ in throw URLError(.notConnectedToInternet) }
        precondition(plays.hasPending)

        plays = StudioPlays(defaults: defaults)
        plays.useAccount("one")
        plays.select(a)
        precondition(!plays.sample(position: 500, rate: 1))
        precondition(!plays.sample(position: 510, rate: 1))
        func listen(_ episode: Episode) {
            plays.select(episode)
            precondition(!plays.sample(position: 0, rate: 1))
            precondition(plays.sample(position: 5, rate: 1))
        }
        listen(b)
        var sent: [String] = []
        await plays.flush { account, play in
            precondition(account == "one" && play.feed == "show")
            sent.append(play.item)
            if sent.count == 1 {
                listen(a)
                await plays.flush { _, _ in preconditionFailure("Concurrent sender") }
            }
        }
        precondition(sent == ["a", "b", "a"] && !plays.hasPending)
        plays = StudioPlays(defaults: defaults)
        plays.useAccount("one")
        plays.select(a)
        precondition(!plays.sample(position: 5, rate: 1))
        precondition(!plays.sample(position: 15, rate: 1) && !plays.hasPending)
        plays.select(nil) // finished, then replayed
        listen(a)
        listen(b)
        await plays.flush { account, play in
            precondition(account == "one" && play.item == "a")
            plays.useAccount("two")
            precondition(!plays.hasPending)
            listen(a)
        }
        precondition(plays.hasPending)
        plays.useAccount("one")
        listen(a)
        sent = []
        await plays.flush { account, play in
            precondition(account == "one")
            sent.append(play.item)
            if play.item == "b" { throw URLError(.notConnectedToInternet) }
        }
        precondition(sent == ["b"] && plays.hasPending)
        await plays.flush { _, play in sent.append(play.item) }
        precondition(sent == ["b", "b", "a"] && !plays.hasPending)
        plays.useAccount("two")
        precondition(plays.hasPending)
        await plays.flush { account, play in
            precondition(account == "two" && play.item == "a")
        }
        precondition(!plays.hasPending)
        print("Studio play threshold, deduplication, offline delivery and account checks passed.")
    }
}
