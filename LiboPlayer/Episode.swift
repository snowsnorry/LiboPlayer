import Foundation

struct Show: Codable, Identifiable, Hashable {
    let id, name: String
    let artwork: String?
    var lastEpisode: Double? = nil

    var episodeCount: Int? = nil
    var feedURL: URL? = nil
    var shortDescription: String? = nil
    var fullDescription: String? = nil

    static func recentlyUpdated(_ followed: [Self], archives: [String: [Episode]]) -> [Self] {
        followed.compactMap { show -> Self? in
            var result = show
            if let episodes = archives[show.id] {
                // PodcastLibrary stores each archive newest first, in the same order as Latest Episodes.
                result.lastEpisode = episodes.first?.published
            }
            guard let date = result.lastEpisode, date > 0 else { return nil }
            return result
        }.sorted { lhs, rhs in
            if lhs.lastEpisode == rhs.lastEpisode { return alphabetical(lhs, rhs) }
            return (lhs.lastEpisode ?? 0) > (rhs.lastEpisode ?? 0)
        }
    }

    static func alphabetical(_ lhs: Self, _ rhs: Self) -> Bool {
        let order = lhs.name.localizedStandardCompare(rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
}

struct StudioCategory: Codable, Hashable, Identifiable {
    let id, name: String
}

struct Episode: Codable, Identifiable, Hashable {
    let id, showID, name: String
    let published, duration: Double
    var locked: Bool
    let played: Bool
    let artwork: String?
    var track: String?
    var access: Access? = nil
    var description: String? = nil
    var season: Int? = nil
    var episodeNumber: Int? = nil
    var studioSeasonID: String? = nil
    enum Access: String, Codable { case subscription, guide }

    var offlineMetadata: Self {
        var copy = self
        copy.track = nil
        return copy
    }

    var streamURL: URL? {
        guard let track, let url = URL(string: track), url.scheme == "https" else { return nil }
        return url
    }

    static func precedes(_ a: Self, _ b: Self) -> Bool {
        a.published == b.published ? a.id < b.id : a.published > b.published
    }

    static func next(after current: Self, in ordered: [Self], finished: (Self) -> Bool) -> Self? {
        ordered.first { $0.id != current.id && precedes(current, $0) && !$0.locked && !finished($0) }
    }
}

struct HistoryItem: Identifiable {
    let episode: Episode
    let show: Show?
    let date: Date
    var id: String { episode.id }

    enum Period: Hashable {
        case today, yesterday, week, month(Date)
    }

    struct Group: Identifiable {
        let id: Period
        var items: [HistoryItem]
    }

    // The archive is newest first. Use local calendar days, including across DST changes.
    static func groups(_ archive: [Self], now: Date, calendar: Calendar, query: EpisodeQuery,
                       isFinished: (Episode) -> Bool) -> [Group] {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? yesterday
        let term = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var groups: [Group] = []
        var monthStart = today
        for item in archive {
            guard term.isEmpty || item.episode.name.localizedStandardContains(term) ||
                    item.show?.name.localizedStandardContains(term) == true,
                  !query.hidesPlayed || !isFinished(item.episode) else { continue }
            let period: Period
            if item.date >= today { period = .today }
            else if item.date >= yesterday { period = .yesterday }
            else if item.date >= week { period = .week }
            else {
                if item.date < monthStart {
                    monthStart = calendar.dateInterval(of: .month, for: item.date)?.start ?? item.date
                }
                period = .month(monthStart)
            }
            if groups.last?.id != period { groups.append(Group(id: period, items: [])) }
            groups[groups.count - 1].items.append(item)
        }
        return groups
    }
}

struct ListeningHistory: Codable {
    static let startThreshold: Double = 5
    var appliedCloudRevision: [String: String]?
    var positions: [String: Double] = [:]
    var recentIDs: [String]?
    var resumeEpisodes: [String: Episode]?
    var completed: Set<String> = []
    // Older histories contain only positions and completed IDs.
    private var unplayed: Set<String>?

    init() {}

    var pendingMarks: [String: Bool] {
        var marks = Dictionary(uniqueKeysWithValues: completed.map { ($0, true) })
        for id in unplayed ?? [] { marks[id] = false }
        return marks
    }

    func hasPendingMark(_ id: String, played: Bool) -> Bool {
        played ? completed.contains(id) : unplayed?.contains(id) == true
    }

    mutating func acknowledge(_ id: String, played: Bool) {
        if played { completed.remove(id) } else { unplayed?.remove(id) }
    }

    func isFinished(_ id: String, serverPlayed: Bool) -> Bool {
        if unplayed?.contains(id) == true { return false }
        return completed.contains(id) || serverPlayed
    }

    func resume(_ episode: Episode) -> Double {
        let value = positions[episode.id] ?? 0
        return value.isFinite && value > 0 && (episode.duration <= 0 || value < episode.duration) ? value : 0
    }

    func hasStarted(_ episode: Episode) -> Bool {
        // A saved zero is an explicit seek to the beginning. Fresh episodes have no entry.
        positions[episode.id] == 0 || resume(episode) > 0
    }

    func shouldSavePosition(_ seconds: Double, for episode: Episode, manualSeek: Bool = false) -> Bool {
        seconds.isFinite && seconds >= 0 && (manualSeek || seconds >= Self.startThreshold || hasStarted(episode))
    }

    mutating func record(_ seconds: Double, for episode: Episode) {
        guard seconds.isFinite, seconds >= 0 else { return }
        positions[episode.id] = seconds
        if resumeEpisodes == nil { resumeEpisodes = [:] }
        if resumeEpisodes?[episode.id] == nil { resumeEpisodes?[episode.id] = episode.offlineMetadata }
        if recentIDs?.first != episode.id {
            if recentIDs == nil { recentIDs = [] }
            recentIDs?.removeAll { $0 == episode.id }
            recentIDs?.insert(episode.id, at: 0)
        }
    }

    mutating func removePosition(_ id: String) {
        positions.removeValue(forKey: id)
        resumeEpisodes?.removeValue(forKey: id)
        recentIDs?.removeAll { $0 == id }
    }

    mutating func finish(_ id: String) {
        unplayed?.remove(id)
        completed.insert(id)
        removePosition(id)
    }

    mutating func markUnplayed(_ id: String) {
        clearLocalStatus(id)
        if unplayed == nil { unplayed = [] }
        unplayed?.insert(id)
    }

    mutating func clearLocalStatus(_ id: String) {
        completed.remove(id)
        unplayed?.remove(id)
        removePosition(id)
    }
}

struct EpisodeQuery: Hashable {
    enum Season: Hashable { case numbered(Int), other, latest }
    var season: Season? = nil
    var title = ""
    var hidesPlayed = false

    func resolvedSeason(in episodes: [Episode]) -> Season? {
        guard season == .latest else { return season }
        let numbered = episodes.filter { $0.season != nil }
        guard let newest = numbered.min(by: Episode.precedes), let number = newest.season,
              numbered.contains(where: { $0.season != number }) else { return nil }
        return .numbered(number)
    }

    func results(in episodes: [Episode], isFinished: (Episode) -> Bool) -> [Episode] {
        let term = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let season = resolvedSeason(in: episodes)
        if season == nil && !hidesPlayed && term.isEmpty { return episodes }
        return episodes.filter { episode in
            if let season, season != (episode.season.map(Season.numbered) ?? .other) { return false }
            guard term.isEmpty || episode.name.localizedStandardContains(term) else { return false }
            return !hidesPlayed || !isFinished(episode)
        }
    }
}
