import Foundation

@main
struct PlaybackOrderChecks {
    static func episode(_ id: String, show: String, date: Double, locked: Bool = false) -> Episode {
        Episode(id: id, showID: show, name: id, published: date, duration: 600, locked: locked,
                played: false, artwork: nil, track: nil)
    }

    static func checkHistoryGroups() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Prague")!
        // The last seven local days cross both a DST change and a month boundary.
        let now = calendar.date(from: DateComponents(year: 2026, month: 4, day: 2, hour: 10))!
        let midnight = calendar.startOfDay(for: now)
        let dates = [0, 1, 2, 6, 7, 9, 50]
        let items = dates.map { day -> HistoryItem in
            let date = calendar.date(byAdding: .day, value: -day, to: midnight)!
            let show = Show(id: "s", name: day == 2 ? "Архив" : "Шоу", artwork: nil)
            return HistoryItem(episode: episode("item-\(day)", show: "s", date: 0), show: show, date: date)
        }
        func groups(_ query: EpisodeQuery) -> [HistoryItem.Group] {
            HistoryItem.groups(items, now: now, calendar: calendar, query: query) { $0.id == "item-1" }
        }
        let march = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let february = calendar.date(from: DateComponents(year: 2026, month: 2, day: 1))!
        let all = groups(EpisodeQuery())
        precondition(all.map(\.id) == [.today, .yesterday, .week, .month(march), .month(february)])
        precondition(all.map { $0.items.count } == [1, 1, 2, 2, 1])
        precondition(groups(EpisodeQuery(title: "архив")).first?.items.first?.id == "item-2")
        precondition(groups(EpisodeQuery(title: "item-1", hidesPlayed: true)).isEmpty)
        precondition(groups(EpisodeQuery(hidesPlayed: true)).map(\.id) == [.today, .week, .month(march), .month(february)])
    }

    static func main() throws {
        checkHistoryGroups()
        let current = episode("a3", show: "A", date: 40)
        let finished = episode("b2", show: "B", date: 30)
        let partial = episode("b1", show: "B", date: 20)
        let fresh = episode("a1", show: "A", date: 10)
        let locked = episode("x", show: "B", date: 25, locked: true)
        let feed = [fresh, partial, current, locked, finished].sorted(by: Episode.precedes)
        precondition(feed.map(\.id) == ["a3", "b2", "x", "b1", "a1"])
        var history = ListeningHistory()
        history.finish(finished.id)
        history.positions[partial.id] = 83
        history = try JSONDecoder().decode(ListeningHistory.self, from: JSONEncoder().encode(history))
        func next(_ item: Episode, in rows: [Episode]) -> Episode? {
            Episode.next(after: item, in: rows) { history.completed.contains($0.id) }
        }
        precondition(next(current, in: feed) == partial && history.resume(partial) == 83)
        precondition(next(current, in: feed.filter { $0.showID != current.showID }) == partial)
        history.finish(partial.id)
        precondition(next(current, in: feed) == fresh && history.resume(fresh) == 0)
        precondition(next(fresh, in: feed) == nil)
        let simultaneous = episode("z", show: "B", date: current.published)
        precondition(next(current, in: [current, simultaneous]) == simultaneous)
        var older = fresh
        older.season = 8
        var newer = partial
        newer.season = 2
        let archive = [older, current, newer]
        let latest = EpisodeQuery(season: .latest)
        precondition(latest.results(in: archive, isFinished: { _ in false }) == [newer])
        precondition(latest.results(in: [current, older], isFinished: { _ in false }) == [current, older])
        precondition(latest.resolvedSeason(in: [current]) == nil)
        precondition(EpisodeQuery().results(in: archive, isFinished: { _ in false }) == archive)
        try checkStartThreshold()
        try checkListeningFilters()
        print("Playback order, resume, listening status, history migration and title filters passed.")
    }

    private static func checkStartThreshold() throws {
        let item = episode("Next", show: "A", date: 1)
        var history = ListeningHistory()
        precondition(!history.shouldSavePosition(3, for: item))
        precondition(!history.shouldSavePosition(4.999, for: item))
        precondition(history.shouldSavePosition(5, for: item))
        history.record(5, for: item)
        precondition(history.hasStarted(item) && history.shouldSavePosition(1, for: item))

        history.markUnplayed(item.id)
        precondition(!history.hasStarted(item))
        for target in [0.0, 2.5] {
            precondition(!history.shouldSavePosition(target, for: item))
            precondition(history.shouldSavePosition(target, for: item, manualSeek: true))
            history.record(target, for: item)
            history = try JSONDecoder().decode(ListeningHistory.self, from: JSONEncoder().encode(history))
            precondition(history.hasStarted(item) && history.resume(item) == target)
            precondition(history.shouldSavePosition(3, for: item))
            precondition(history.recentIDs == [item.id])
            history.finish(item.id)
            precondition(!history.hasStarted(item) && history.recentIDs == [])
        }
    }

    private static func checkListeningFilters() throws {
        let oldData = Data(#"{"positions":{"История":83},"completed":["Финал"]}"#.utf8)
        var history = try JSONDecoder().decode(ListeningHistory.self, from: oldData)
        precondition(history.pendingMarks == ["Финал": true])
        var pending = history
        pending.markUnplayed("Финал")
        pending.acknowledge("Финал", played: true)
        precondition(pending.pendingMarks == ["Финал": false])
        pending.positions["Финал"] = 12
        pending.acknowledge("Финал", played: false)
        precondition(pending.pendingMarks.isEmpty && pending.positions["Финал"] == 12)
        precondition(pending.isFinished("Финал", serverPlayed: true))
        precondition(!pending.isFinished("Финал", serverPlayed: false))
        var partial = episode("История", show: "A", date: 20)
        partial.season = 1
        let played = episode("Финал", show: "A", date: 10)
        let serverPlayed = episode("История науки", show: "B", date: 5)
        let episodes = [partial, played, serverPlayed]
        func finished(_ episode: Episode) -> Bool {
            history.isFinished(episode.id, serverPlayed: episode == serverPlayed)
        }
        var query = EpisodeQuery()
        precondition(query.results(in: episodes, isFinished: finished) == episodes)
        query.hidesPlayed = true
        precondition(query.results(in: episodes, isFinished: finished) == [partial])
        precondition(history.resume(partial) == 83)
        query.title = "  ИСТОР  "
        query.season = .numbered(1)
        precondition(query.results(in: episodes, isFinished: finished) == [partial])
        history.finish(partial.id)
        precondition(history.resume(partial) == 0)
        precondition(query.results(in: episodes, isFinished: finished).isEmpty)
        query.hidesPlayed = false
        precondition(query.results(in: episodes, isFinished: finished) == [partial])
        query.season = nil
        precondition(query.results(in: episodes, isFinished: finished) == [partial, serverPlayed])
        history.markUnplayed(serverPlayed.id)
        history = try JSONDecoder().decode(ListeningHistory.self, from: JSONEncoder().encode(history))
        query.hidesPlayed = true
        precondition(query.results(in: episodes, isFinished: finished) == [serverPlayed])
        query.title = "missing"
        precondition(query.results(in: episodes, isFinished: finished).isEmpty)
        history.finish(serverPlayed.id)
        precondition(finished(serverPlayed))
        history.clearLocalStatus(partial.id)
        precondition(!finished(partial))
    }
}
