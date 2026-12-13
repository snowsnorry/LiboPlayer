import Foundation

/// One local playback clock for the library and Studio. Remote position updates are never plays.
@MainActor
final class StudioPlays {
    struct Play: Codable, Equatable {
        let feed, item: String
    }

    private struct State: Codable {
        var current: Play?
        var startedAt: Double?
        var alreadyReported: Bool?
        var listened: Double = 0
        var pending: [Play] = []
    }

    private let defaults: UserDefaults
    private var state = State()
    private var previous: (position: Double, rate: Double)?
    private var sending = Set<String>()
    private var account: String?
    private var storage: String?
    private var advanced = false
    var hasPending: Bool { !state.pending.isEmpty }
    var needsSamples: Bool { state.current != nil }
    var sessionStart: Double? { state.startedAt }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func load(_ account: String) -> State {
        let data = defaults.data(forKey: "studio.plays.v1." + account)
        return data.flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    private func save(_ value: State, for account: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: "studio.plays.v1." + account)
        }
    }

    func useAccount(_ account: String?, guestOwner: String? = nil) {
        let key = account ?? guestOwner.map { "guest." + $0 }
        guard key != storage else { return }
        self.account = account
        storage = key
        previous = nil
        advanced = false
        state = key.map(load) ?? State()
    }

    func select(_ episode: Episode?) {
        previous = nil
        guard let storage else { return }
        let play = episode.map { Play(feed: $0.showID, item: $0.id) }
        guard state.current != play || (play != nil && state.startedAt == nil) else { return }
        // A pre-history session may already have posted. Require five new seconds locally.
        state.alreadyReported = state.current == play && state.listened >= ListeningHistory.startThreshold
        state.current = play
        state.startedAt = play == nil ? nil : Date().timeIntervalSince1970
        state.listened = 0
        advanced = false
        save(state, for: storage)
    }

    // Close the previous playback interval before pausing, seeking or changing speed.
    // A zero rate discards the baseline, so a seek or a restored offset adds no time.
    func sample(position: Double, rate: Float) -> Bool {
        guard let storage, let play = state.current else { return false }
        let start = previous
        previous = rate > 0 && position.isFinite ? (position, Double(rate)) : nil
        guard let start, position.isFinite, position > start.position else { return false }
        advanced = true
        guard state.listened < ListeningHistory.startThreshold else { return false }
        state.listened += (position - start.position) / start.rate
        let reached = state.listened >= ListeningHistory.startThreshold
        if reached, account != nil, state.alreadyReported != true { state.pending.append(play) }
        // Checkpoint the threshold and the queued event together before sending.
        save(state, for: storage)
        return reached
    }

    func takeHistoryCheckpoint(for id: String) -> Double? {
        guard advanced, state.current?.item == id, state.listened >= ListeningHistory.startThreshold else { return nil }
        advanced = false
        return state.startedAt
    }

    func flush(send: (String, Play) async throws -> Void) async {
        guard let account, sending.insert(account).inserted else { return }
        defer { sending.remove(account) }
        while self.account == account, let play = state.pending.first {
            do {
                try await send(account, play)
            } catch {
                return
            }
            // Only this sender removes entries. Other callbacks can append during the POST.
            if self.account == account {
                state.pending.removeFirst()
                save(state, for: account)
            } else {
                var original = load(account)
                guard original.pending.first == play else { return }
                original.pending.removeFirst()
                save(original, for: account)
            }
        }
    }
}
