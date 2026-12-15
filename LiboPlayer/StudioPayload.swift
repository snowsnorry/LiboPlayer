import Foundation

enum HomeSection: Hashable {
    case listening, selection(String), editors, investigations, investigation(String), weekly, top, allShows

    func title(in home: StudioHome) -> String {
        switch self {
        case .listening: AppLocalization.string("Continue Listening")
        case .selection(let id): home.selections.first { $0.id == id }?.title ?? ""
        case .editors: AppLocalization.string("Editors’ Picks")
        case .investigations: AppLocalization.string("Editorial Investigations")
        case .investigation(let id): home.investigations.first { $0.id == id }?.title ?? ""
        case .weekly: AppLocalization.string("New This Week")
        case .top: AppLocalization.string("Top This Month")
        case .allShows: AppLocalization.string("All Shows")
        }
    }
}

struct StudioHome: Codable {
    struct Selection: Identifiable, Codable {
        let id, title: String
        let episodeIDs: [String]
        var artwork: String? = nil

        func commonShow(in items: [String: Episode], resolve: (Episode) -> Show?) -> Show? {
            guard let id = episodeIDs.first, let first = items[id], !first.showID.isEmpty,
                  episodeIDs.dropFirst().allSatisfy({ items[$0]?.showID == first.showID }) else { return nil }
            return resolve(first)
        }
    }

    struct Investigation: Identifiable, Codable {
        let id, title, showID: String
        let season: Int
        let artwork: String?

        func orderedEpisodes(in archive: [Episode]) -> [Episode] {
            archive.filter { episode in
                guard episode.showID == showID else { return false }
                if let seasonID = episode.studioSeasonID { return seasonID == id }
                return episode.season == season
            }.sorted { lhs, rhs in
                if lhs.published != rhs.published { return lhs.published < rhs.published }
                // Unnumbered entries (including trailers) precede numbered parts at the same instant.
                let left = lhs.episodeNumber ?? 0
                let right = rhs.episodeNumber ?? 0
                return left == right ? lhs.id < rhs.id : left < right
            }
        }
    }

    var selections: [Selection] = []
    var investigations: [Investigation] = []
    var editors: [Episode] = []
    var weekly: [Episode] = []
    var topIDs: [String] = []
    var showCount: Int?
    var removedShowIDs: Set<String>?
}

enum StudioPayload {
    typealias Row = [String: Any]

    static func rows(from data: Data) throws -> [Row] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Row] else { throw LibraryError.unavailable }
        return rows
    }

    static func identifier(_ value: Any?) -> String? {
        if let value = value as? String, !value.isEmpty { return value }
        return (value as? NSNumber)?.stringValue
    }

    // Match the web player's truth tests. Some API flags contain a nonempty string.
    static func flag(_ value: Any?) -> Bool {
        if let value = value as? NSNumber { return value.boolValue }
        if let value = value as? String { return !value.isEmpty }
        return value != nil && !(value is NSNull)
    }

    static func played(_ value: Any?) -> [String] {
        if let ids = value as? [Any] { return ids.compactMap { $0 as? String } }
        return (value as? Row)?.compactMap { flag($0.value) ? $0.key : nil } ?? []
    }

    private static func number(_ value: Any?) -> Double {
        if let value = value as? NSNumber { return value.doubleValue }
        return (value as? String).flatMap(Double.init) ?? 0
    }

    private static func timestamp(_ value: Any?) -> Double {
        let time = value as? Row
        return number(time?["_seconds"]) + number(time?["_nanoseconds"]) / 1e9
    }

    private static func artwork(_ row: Row, fallback: String) -> String? {
        #if os(watchOS)
        return WatchArtwork.address(row["pic_200"] as? String, row["pic_500"] as? String, row[fallback] as? String)
        #else
        for key in ["pic_500", "pic_200", fallback] {
            if let url = row[key] as? String, !url.isEmpty { return url }
        }
        return nil
        #endif
    }

    private static func embeddedRows(_ name: String, in data: Data) throws -> [Row]? {
        guard let html = String(data: data, encoding: .utf8) else { throw LibraryError.unavailable }
        let pattern = #"<script\b[^>]*>\s*(?:let|const|var)\s+"# + name + #"\s*=\s*"#
        guard let start = html.range(of: pattern, options: .regularExpression) else { return nil }
        guard let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else {
            throw LibraryError.unavailable
        }
        let payload = html[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let json = payload.hasSuffix(";") ? payload.dropLast() : payload[...]
        return try rows(from: Data(json.utf8))
    }

    static func shows(from data: Data) throws -> [Show] {
        guard let feeds = try embeddedRows("feeds", in: data) else { throw LibraryError.unavailable }
        // The catalog's lastEpisode is an old ordering hint. The fresh list contains real publications.
        let fresh = (try? embeddedRows("fresh", in: data)) ?? []
        var published: [String: Double] = [:]
        for row in fresh where row["active"] as? Bool != false {
            guard let id = row["feed"] as? String else { continue }
            let date = timestamp(row["createdAt"])
            if date > (published[id] ?? 0) { published[id] = date }
        }
        return try feeds.sorted { timestamp($0["lastEpisode"]) > timestamp($1["lastEpisode"]) }.map { feed in
            guard let id = feed["id"] as? String, let name = feed["name"] as? String else { throw LibraryError.unavailable }
            return Show(id: id, name: name, artwork: artwork(feed, fallback: "image"), lastEpisode: published[id],
                        episodeCount: identifier(feed["items"]).flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil },
                        feedURL: text(feed["url"]).flatMap(URL.init(string:)), shortDescription: text(feed["descriptionShort"]), fullDescription: text(feed["descriptionFull"]))
        }
    }

    static func removedShows(from data: Data) -> Set<String> {
        let feeds = (try? embeddedRows("feeds", in: data)) ?? []
        return Set(feeds.compactMap { row in
            row["active"] as? Bool == false ? identifier(row["id"]) : nil
        })
    }

    static func watchHome(from data: Data) throws -> StudioHome {
        // Reject error pages without replacing a usable offline home.
        guard let feeds = try embeddedRows("feeds", in: data) else { throw LibraryError.unavailable }
        var result = home(from: data, paid: false, guide: false, feeds: feeds)
        result.removedShowIDs = Set(feeds.compactMap { $0["active"] as? Bool == false ? identifier($0["id"]) : nil })
        return result
    }

    static func home(from data: Data, paid: Bool, guide: Bool, feeds: [Row]? = nil) -> StudioHome {
        func rows(_ key: String) -> [Row] { (try? embeddedRows(key, in: data)) ?? [] }
        var result = StudioHome()
        result.selections = rows("customBlocks").compactMap { row in
            guard row["active"] as? Bool != false, let id = identifier(row["id"]),
                  let title = text(row["name"]) else { return nil }
            var seen = Set<String>()
            let ids = (row["listing"] as? [Row] ?? []).compactMap { identifier($0["item"]) }.filter { seen.insert($0).inserted }
            return StudioHome.Selection(id: id, title: title, episodeIDs: ids, artwork: text(row["pic"]))
        }
        result.investigations = rows("seasons").compactMap { row in
            guard row["active"] as? Bool != false, let id = identifier(row["id"]), let title = text(row["name"]),
                  let feed = identifier(row["feed"]), let season = identifier(row["season"]).flatMap(Int.init) else { return nil }
            return StudioHome.Investigation(id: id, title: title, showID: feed, season: season, artwork: artwork(row, fallback: "pic"))
        }
        result.editors = episodes(rows("edChoice"), showID: nil, paid: paid, guide: guide)
        result.weekly = episodes(Array(rows("fresh").reversed().prefix(7)), showID: nil, paid: paid, guide: guide)
        let shows = feeds ?? rows("feeds")
        result.showCount = shows.count
        result.topIDs = shows.filter { flag($0["top"]) }.compactMap { identifier($0["id"]) }
        return result
    }

    static func categories(from data: Data) throws -> [StudioCategory] {
        var seen = Set<String>()
        return try (embeddedRows("tags", in: data) ?? []).compactMap { row in
            guard row["active"] as? Bool != false, let id = identifier(row["id"]), let name = row["name"] as? String,
                  seen.insert(id).inserted else { return nil }
            return StudioCategory(id: id, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func locked(_ row: Row, paid: Bool, guide: Bool) -> Bool {
        flag(row["paid"]) && !(flag(row["audioguide"]) ? guide : paid)
    }

    static func description(in row: Row) -> String? {
        text(row["description"])
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func episodes(_ rows: [Row], showID: String?, paid: Bool, guide: Bool) -> [Episode] {
        var seen = Set<String>()
        var episodes: [Episode] = rows.compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty, let feed = showID ?? row["feed"] as? String,
                  !feed.isEmpty, row["active"] as? Bool != false, seen.insert(id).inserted else { return nil }
            let locked = locked(row, paid: paid, guide: guide)
            let name = row["name"] as? String
            return Episode(id: id, showID: feed, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? AppLocalization.string("Untitled Episode"),
                           published: timestamp(row["createdAt"]), duration: number(row["length"]),
                           locked: locked, played: flag(row["played"]), artwork: artwork(row, fallback: "pic"),
                           track: locked ? nil : row["track"] as? String,
                           access: flag(row["paid"]) ? (flag(row["audioguide"]) ? .guide : .subscription) : nil,
                           description: description(in: row),
                           season: identifier(row["season"]).flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil },
                           episodeNumber: identifier(row["episode"]).flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil },
                           studioSeasonID: identifier(row["seasonId"]))
        }
        if showID != nil { fillSeasonGaps(in: &episodes) }
        return episodes
    }

    private static func fillSeasonGaps(in episodes: inout [Episode]) {
        let order = episodes.indices.sorted { Episode.precedes(episodes[$1], episodes[$0]) }
        var previousAnchor: Int?
        for (position, index) in order.enumerated() where episodes[index].season != nil {
            defer { previousAnchor = position }
            guard let start = previousAnchor, position > start + 1 else { continue }
            let first = episodes[order[start]]
            let last = episodes[index]
            guard first.season == last.season, first.published > 0,
                  let firstNumber = first.episodeNumber, let lastNumber = last.episodeNumber,
                  firstNumber < lastNumber else { continue }

            // Only bridge a numbered sequence bracketed by explicit entries in the same season.
            let gap = order[(start + 1)..<position]
            var previousNumber = firstNumber
            let continuous = gap.allSatisfy { index in
                let candidate = episodes[index]
                guard candidate.published >= first.published, candidate.published <= last.published,
                      let number = candidate.episodeNumber, (previousNumber...lastNumber).contains(number)
                else { return false }
                previousNumber = number
                return true
            }
            if continuous {
                for index in gap { episodes[index].season = first.season }
            }
        }
    }
}
