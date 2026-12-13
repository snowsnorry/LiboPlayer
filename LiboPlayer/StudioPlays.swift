import Foundation

/// Local to this device. Cloud position changes must never generate Studio history.
@MainActor
final class StudioPlays {
    struct Play: Codable, Equatable {
        let feed, item: String
    }

    private struct State: Codable {
        var current: Play?
        var listened: Double = 0
        var pending: [Play] = []
    }

    private let defaults: UserDefaults
    private var state = State()
    private var previous: (position: Double, rate: Double)?
    private var sending = Set<String>()
    private var account: String?
    var hasPending: Bool { !state.pending.isEmpty }
    var needsSamples: Bool { state.current != nil && state.listened < ListeningHistory.startThreshold }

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

    func useAccount(_ account: String?) {
        guard account != self.account else { return }
        self.account = account
        previous = nil
        state = account.map(load) ?? State()
    }

    func select(_ episode: Episode?) {
        previous = nil
        guard let account else { return }
        let play = episode.map { Play(feed: $0.showID, item: $0.id) }
        guard state.current != play else { return }
        state.current = play
        state.listened = 0
        save(state, for: account)
    }

    // Close the previous playback interval before pausing, seeking or changing speed.
    // A zero rate discards the baseline, so a seek or a restored offset adds no time.
    func sample(position: Double, rate: Float) -> Bool {
        guard needsSamples, let account, let play = state.current else { return false }
        let start = previous
        previous = rate > 0 && position.isFinite ? (position, Double(rate)) : nil
        guard let start, position.isFinite, position > start.position else { return false }
        state.listened += (position - start.position) / start.rate
        let reached = state.listened >= ListeningHistory.startThreshold
        if reached { state.pending.append(play) }
        // Checkpoint the threshold and the queued event together before sending.
        save(state, for: account)
        return reached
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
