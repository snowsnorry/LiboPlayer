import Foundation

struct SearchResults {
    enum Filter: CaseIterable { case top, shows, episodes }

    enum Row: Identifiable {
        case show(Show)
        case episode(Episode)

        var id: String {
            switch self {
            case .show(let show): "show:" + show.id
            case .episode(let episode): "episode:" + episode.id
            }
        }
    }

    let rows: [Row]
    let episodes: [Episode]

    func visibleRows(_ filter: Filter) -> [Row] {
        switch filter {
        case .top: rows
        case .shows:
            rows.filter { row in
                if case .show = row { return true }
                return false
            }
        case .episodes: episodes.map(Row.episode)
        }
    }

    // Scan downloaded metadata away from the UI thread, including long show notes.
    static func library(term: String, shows: [Show], episodes: [Episode]) async -> SearchResults {
        SearchResults(term: term, shows: shows, libraryEpisodes: episodes)
    }

    init(term: String, shows: [Show], remote: StudioSearchResults? = nil, libraryEpisodes: [Episode] = []) {
        var ranked: [(row: Row, rank: Int, date: Double)] = []
        for show in shows {
            let rank = Self.rank(show.name, term: term, isShow: true)
            if let rank {
                ranked.append((.show(show), rank, show.lastEpisode ?? 0))
            } else if remote?.showIDs.contains(show.id) == true {
                ranked.append((.show(show), 5, show.lastEpisode ?? 0))
            }
        }
        var seen = Set<String>()
        for episode in remote?.episodes ?? libraryEpisodes where seen.insert(episode.id).inserted {
            if Task.isCancelled { break }
            let rank: Int
            if let title = Self.rank(episode.name, term: term, isShow: false) {
                rank = title
            } else if let remote {
                rank = remote.titleMatches.contains(episode.id) ? 5 : 6
            } else if episode.description?.localizedStandardContains(term) == true {
                rank = 6
            } else {
                continue
            }
            ranked.append((.episode(episode), rank, episode.published))
        }
        ranked.sort {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.date > $1.date
        }
        rows = ranked.map(\.row)
        episodes = rows.compactMap { row in
            if case .episode(let episode) = row { return episode }
            return nil
        }
    }

    private static func rank(_ title: String, term: String, isShow: Bool) -> Int? {
        guard let range = title.localizedStandardRange(of: term) else { return nil }
        if range.lowerBound == title.startIndex {
            if range.upperBound == title.endIndex { return isShow ? 0 : 1 }
            return isShow ? 2 : 3
        }
        let before = title[title.index(before: range.lowerBound)]
        let after = title[range.upperBound...].first
        if !before.isLetter && !before.isNumber && after?.isLetter != true && after?.isNumber != true { return 4 }
        return 5
    }
}
