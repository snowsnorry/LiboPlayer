import Foundation

enum EpisodeListContext: Codable, Hashable {
    case catalog(EpisodeQuery)
    case searchResults([Episode]) // Previously saved search screens
    case orderedResults([Episode])
}

enum PlaybackQueueSection: String {
    case manual, upcoming
}

struct PlaybackQueue: Codable {
    static let limit = 20
    private(set) var manual: [Episode] = []
    // Keep promoted entries in their original slots until played or explicitly skipped.
    private var continuation: [Episode] = []

    var upcoming: [Episode] {
        let queued = Set(manual.map(\.id))
        return continuation.filter { !queued.contains($0.id) }
    }

    func candidates(after episode: Episode, in rows: [Episode], towardStart: Bool,
                    finished: (Episode) -> Bool) -> [Episode] {
        guard var index = rows.firstIndex(where: { $0.id == episode.id }) else { return [] }
        var seen = Set(manual.map(\.id))
        seen.insert(episode.id)
        var result: [Episode] = []
        while result.count < Self.limit {
            index += towardStart ? -1 : 1
            guard rows.indices.contains(index) else { break }
            let next = rows[index]
            if !next.locked, seen.insert(next.id).inserted, !finished(next) {
                result.append(next.offlineMetadata)
            }
        }
        return result
    }

    mutating func begin(_ episode: Episode, followedBy episodes: [Episode]) {
        remove(episode, from: .manual)
        continuation = episodes
    }

    mutating func enqueue(_ episode: Episode, first: Bool) {
        guard !episode.locked else { return }
        remove(episode, from: .manual)
        if first { manual.insert(episode.offlineMetadata, at: 0) }
        else { manual.append(episode.offlineMetadata) }
    }

    mutating func removeFinished(fromUpcoming finished: (Episode) -> Bool) -> Bool {
        let count = continuation.count
        continuation.removeAll(where: finished)
        return continuation.count != count
    }

    mutating func clear() { manual.removeAll() }

    mutating func remove(_ episode: Episode, from section: PlaybackQueueSection) {
        switch section {
        case .manual: manual.removeAll { $0.id == episode.id }
        case .upcoming: continuation.removeAll { $0.id == episode.id }
        }
    }

    mutating func move(_ episode: Episode, to target: Episode, in section: PlaybackQueueSection) {
        var rows = section == .manual ? manual : upcoming
        guard let start = rows.firstIndex(where: { $0.id == episode.id }),
              let end = rows.firstIndex(where: { $0.id == target.id }), start != end else { return }
        rows.insert(rows.remove(at: start), at: end)
        reorder(rows, in: section)
    }

    mutating func reorder(_ rows: [Episode], in section: PlaybackQueueSection) {
        let current = section == .manual ? manual : upcoming
        guard current.count == rows.count, Set(current.map(\.id)) == Set(rows.map(\.id)) else { return }
        if section == .manual { manual = rows }
        else {
            let visible = Set(rows.map(\.id))
            let slots = continuation.indices.filter { visible.contains(continuation[$0].id) }
            for (slot, episode) in zip(slots, rows) { continuation[slot] = episode }
        }
    }

    mutating func consume(_ episode: Episode, from section: PlaybackQueueSection) {
        if section == .upcoming, let index = continuation.firstIndex(where: { $0.id == episode.id }) {
            continuation.removeFirst(index + 1)
        } else {
            remove(episode, from: .manual)
            remove(episode, from: .upcoming)
        }
    }
}
