import Foundation

@main
struct PlaybackQueueChecks {
    static func main() throws {
        let rows = (1...30).map { (n: Int) -> Episode in
            Episode(id: String(n), showID: "show", name: "Episode \(n)", published: Double(31 - n),
                    duration: 600, locked: n == 4, played: n == 6, artwork: nil,
                    track: "https://example.com/temporary")
        }
        var queue = PlaybackQueue()
        func candidates(_ index: Int, towardStart: Bool) -> [Episode] {
            queue.candidates(after: rows[index], in: rows, towardStart: towardStart) { $0.played }
        }
        precondition(candidates(0, towardStart: true).isEmpty)
        precondition(candidates(29, towardStart: false).isEmpty)
        precondition(candidates(2, towardStart: true).map(\.id) == ["2", "1"])
        precondition(candidates(27, towardStart: false).map(\.id) == ["29", "30"])
        precondition(candidates(29, towardStart: true).count == 20)
        let season = Array(rows.reversed())
        let continuation = queue.candidates(after: season[0], in: season, towardStart: false, limit: season.count) { $0.played }
        let playable = season.dropFirst().filter { !$0.locked && !$0.played }
        precondition(continuation.map(\.id) == playable.map(\.id))

        let snapshot = candidates(0, towardStart: false)
        precondition(snapshot.count == 20 && snapshot.last?.id == "23")
        precondition(snapshot.allSatisfy { !$0.locked && !$0.played && $0.track == nil })
        queue.begin(rows[0], followedBy: snapshot)
        let a = snapshot[0], b = snapshot[1], c = snapshot[2]
        queue.enqueue(b, first: false)
        queue.enqueue(rows[28], first: true)
        queue.enqueue(b, first: true)
        precondition(queue.manual.map(\.id) == [b.id, rows[28].id])
        precondition(queue.upcoming.count == 19)
        var marked = queue
        let removed = marked.removeFinished(fromUpcoming: { $0.id == a.id || $0.id == b.id })
        precondition(removed && marked.manual.map(\.id) == queue.manual.map(\.id))
        marked.clear()
        marked = try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(marked))
        precondition(marked.upcoming == snapshot.filter { $0.id != a.id && $0.id != b.id })
        queue.move(a, to: c, in: .upcoming)
        queue.clear()
        precondition(queue.upcoming.prefix(3).map(\.id) == [c.id, b.id, a.id])
        queue.enqueue(b, first: true)
        queue.remove(c, from: .upcoming)
        queue = try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue))
        precondition(queue.manual.map(\.id) == [b.id] && queue.upcoming.first == a)
        queue.consume(b, from: .manual)
        precondition(queue.manual.isEmpty && queue.upcoming.count == 18)
        queue.consume(snapshot.last!, from: .upcoming)
        precondition(queue.upcoming.isEmpty)

        queue.enqueue(rows[5], first: false) // Explicit replay of a completed episode.
        queue.enqueue(rows[3], first: true)  // Locked episode.
        queue.enqueue(rows[2], first: true)
        precondition(queue.manual.map(\.id) == ["3", "6"])
        queue.move(rows[5], to: rows[2], in: .manual)
        precondition(queue.manual.map(\.id) == ["6", "3"])
        queue.begin(rows[2], followedBy: candidates(2, towardStart: false))
        precondition(queue.manual.map(\.id) == ["6"])
        precondition(queue.upcoming.count == 20)
        queue.reorder(queue.manual, in: .upcoming)
        precondition(queue.upcoming.count == 20)
        // The watch queue survives relaunch independently of the phone's list.
        let phone = queue
        var watch = PlaybackQueue()
        watch.begin(rows[0], followedBy: [a, b, c])
        watch.enqueue(rows[28], first: true)
        watch.enqueue(b, first: false)
        watch.enqueue(rows[29], first: true)
        watch = try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(watch))
        precondition(watch.manual.map(\.id) == ["30", "29", b.id])
        precondition(watch.manual.allSatisfy { $0.track == nil })
        precondition(watch.upcoming == [a, c])
        watch.remove(rows[28], from: .manual)
        watch.consume(rows[29], from: .manual)
        watch.consume(b, from: .manual)
        precondition(watch.manual.isEmpty && watch.upcoming == [a, c])
        watch.consume(a, from: .upcoming)
        precondition(watch.upcoming == [c] && phone.manual.map(\.id) == ["6"])
        checkInvestigation()
        print("Playback queue checks passed.")
    }

    private static func checkInvestigation() {
        let parts = (0...3).map { number in
            Episode(id: String(number), showID: "show", name: String(number), published: Double(number),
                    duration: 600, locked: false, played: false, artwork: nil)
        }
        var queue = PlaybackQueue()
        var history = ListeningHistory()
        func following(_ index: Int) -> [Episode] {
            queue.candidates(after: parts[index], in: parts, towardStart: false) {
                history.isFinished($0.id, serverPlayed: $0.played)
            }
        }
        precondition(following(0) == Array(parts[1...]))
        precondition(following(1) == Array(parts[2...]))
        precondition(following(2) == [parts[3]])
        precondition(following(3).isEmpty)

        history.record(83, for: parts[1])
        queue.begin(parts[1], followedBy: [parts[0]])
        queue.enqueue(parts[3], first: true)
        queue.begin(parts[1], followedBy: following(1))
        precondition(queue.manual == [parts[3]] && queue.upcoming == [parts[2]])
        precondition(history.resume(parts[1]) == 83)
        history.finish(parts[2].id)
        precondition(following(1).isEmpty)
    }
}
