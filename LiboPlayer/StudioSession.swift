import Foundation
import OSLog

enum StudioSite {
    static let home = URL(string: "https://play.libolibo.me/")!

    static func isPlayer(_ url: URL?) -> Bool {
        url?.scheme == "https" && url?.host == home.host && (url?.port == nil || url?.port == 443)
    }
}

struct Catalog: Codable {
    let account: String?
    let shows: [Show]
    let categories: [StudioCategory]
    let subscriptions: [String: String]
    let played: [String]
}

struct StudioSearchResults {
    let showIDs: Set<String>
    let episodes: [Episode]
    let titleMatches: Set<String>
}

struct EpisodeComment: Identifiable {
    let id: String
    let author: String?
    let date: Date
    let text: String
}

struct CommentRejection: Error {
    let message: String
}

private struct CommentSubmission: Encodable {
    let item: String
    let text: String
    let isPublic: Bool
    let time: Double?

    private enum CodingKeys: String, CodingKey { case item, text, isPublic = "public", new, time }

    func encode(to encoder: Encoder) throws {
        var body = encoder.container(keyedBy: CodingKeys.self)
        try body.encode(item, forKey: .item)
        try body.encode(text, forKey: .text)
        try body.encode(isPublic, forKey: .isPublic)
        try body.encode(true, forKey: .new)
        // Studio expects an explicit null when there's no playback position.
        try body.encode(time, forKey: .time)
    }
}

enum LibraryError: LocalizedError {
    case unavailable, timedOut, offline, expired, noAudio, locked, missingResource, removedResource
    var errorDescription: String? {
        switch self {
        case .missingResource, .removedResource: AppLocalization.string("The requested item is no longer available.")
        case .unavailable: AppLocalization.string("Couldn’t load Libo/Libo. Try again.")
        case .timedOut: AppLocalization.string("Libo/Libo took too long to respond. Try again.")
        case .offline: AppLocalization.string("You’re offline. Check your internet connection and try again.")
        case .expired: AppLocalization.string("Sign in with Telegram to confirm your account.")
        case .noAudio: AppLocalization.string("Audio is currently unavailable for this episode.")
        case .locked: AppLocalization.string("This episode requires a Libo/Libo subscription.")
        }
    }
    static func message(for error: Error) -> String {
        if let error = error as? LibraryError { return error.localizedDescription }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return LibraryError.timedOut.localizedDescription
            case .notConnectedToInternet: return LibraryError.offline.localizedDescription
            default: break
            }
        }
        return LibraryError.unavailable.localizedDescription
    }
}

/// The API redirects rejected sessions to an HTML sign-in page. Inspect the original response.
private final class StudioRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class StudioSession {
    private static let transport: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        settings.timeoutIntervalForRequest = 45
        settings.timeoutIntervalForResource = 90
        return URLSession(configuration: settings, delegate: StudioRedirects(), delegateQueue: nil)
    }()
    private let feedTransport: URLSession
    private let transport: URLSession
    private(set) var credential: StudioCredential?
    private(set) var isAvailable = false
    private(set) var removedShows: Set<String> = []
    private(set) var home = StudioHome()
    private(set) var categories: [StudioCategory] = []
    private var categoryMembers: [String: Set<String>] = [:]
    private var paid = false
    private var guide = false

    init(transport: URLSession? = nil, feedTransport: URLSession? = nil) {
        self.transport = transport ?? Self.transport
        self.feedTransport = feedTransport ?? Self.publicFeeds
    }

    private static let publicFeeds: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForRequest = 8
        settings.timeoutIntervalForResource = 15
        return URLSession(configuration: settings)
    }()

    private func request(_ path: [String], method: String = "GET", query: [URLQueryItem] = [],
                         body: (any Encodable)? = nil, credential: StudioCredential? = nil) async throws -> Data {
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw LibraryError.unavailable }
        let endpoint = path.reduce(StudioSite.home) { $0.appending(component: $1) }
        var request = URLRequest(url: query.isEmpty ? endpoint : endpoint.appending(queryItems: query))
        request.httpMethod = method
        if let credential {
            request.setValue("Bearer " + credential.token, forHTTPHeaderField: "Authorization")
            if credential.signedIn { request.setValue("true", forHTTPHeaderField: "webAuthed") }
        }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LibraryError.unavailable }
        if http.statusCode == 410 { throw LibraryError.removedResource }
        if http.statusCode == 404 { throw LibraryError.missingResource }
        if http.statusCode == 401 { throw LibraryError.expired }
        if (300..<400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location"),
           let url = URL(string: location, relativeTo: endpoint)?.absoluteURL,
           StudioSite.isPlayer(url), url.path == "/auth" { throw LibraryError.expired }
        guard (200..<300).contains(http.statusCode) else { throw LibraryError.unavailable }
        if !path.isEmpty, http.mimeType == "text/html" {
            // Studio can label a plain ID as HTML. Never accept a sign-in page as a receipt.
            guard path == ["api", "plays"], let receipt = String(data: data, encoding: .utf8),
                  !receipt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !receipt.contains("<") else { throw LibraryError.unavailable }
        }
        return data
    }

    private func api(_ path: [String], method: String = "GET", query: [URLQueryItem] = [],
                     body: (any Encodable)? = nil) async throws -> Data {
        guard let credential else { throw LibraryError.expired }
        do { return try await request(["api"] + path, method: method, query: query, body: body, credential: credential) }
        catch LibraryError.expired {
            isAvailable = false
            throw LibraryError.expired
        }
    }

    func guest() async throws -> StudioCredential {
        struct Guest: Decodable { let token: String }
        let data = try await request(["authPlayer"], method: "POST")
        let token = try JSONDecoder().decode(Guest.self, from: data).token
        guard !token.isEmpty else { throw LibraryError.unavailable }
        return StudioCredential(token: token, signedIn: false)
    }

    func validateMember(_ candidate: StudioCredential) async throws -> StudioCredential {
        credential = candidate
        let user = try await profile()
        guard let id = StudioPayload.identifier(user["tgId"]), candidate.accountID == nil || candidate.accountID == id else {
            throw LibraryError.expired
        }
        var result = candidate
        result.accountID = id
        result.profile = StudioProfile(user: user)
        credential = result
        return result
    }

    func startSession(using saved: StudioCredential?) async throws -> [String] {
        if let saved { credential = saved } else { credential = try await guest() }
        let user: [String: Any]
        do { user = try await profile() }
        catch LibraryError.expired where saved?.signedIn == false {
            credential = try await guest()
            user = try await profile()
        }
        let account = StudioPayload.identifier(user["tgId"])
        if credential?.signedIn == true && account == nil { throw LibraryError.expired }
        if var current = credential, let account {
            guard current.accountID == nil || current.accountID == account else { throw LibraryError.expired }
            current.accountID = account
            current.profile = StudioProfile(user: user)
            credential = current
        }
        paid = StudioPayload.flag(user["paid"])
        guide = StudioPayload.flag(user["guide"])
        isAvailable = true
        return StudioPayload.played(user["played"])
    }

    func publicPage() async throws -> Data { try await request([]) }

    func catalog(using saved: StudioCredential?) async throws -> Catalog {
        let played = try await startSession(using: saved)
        let subscriptions = try await readSubscriptions()
        let page = try await publicPage()
        let paidAccess = paid
        let guideAccess = guide
        let (shows, categories, parsedHome) = try await Task.detached(priority: .userInitiated) {
            let shows = try StudioPayload.shows(from: page)
            let categories = try StudioPayload.categories(from: page)
            let home = StudioPayload.home(from: page, paid: paidAccess, guide: guideAccess)
            return (shows, categories, home)
        }.value
        try Task.checkCancellation()
        removedShows = StudioPayload.removedShows(from: page)
        home = parsedHome
        self.categories = categories
        categoryMembers.removeAll()
        Logger(subsystem: "app.liboplayer.ios", category: "StudioSession").notice("Native catalog loaded")
        return Catalog(account: credential?.accountID, shows: shows, categories: categories, subscriptions: subscriptions,
                       played: played)
    }

    private func profile() async throws -> [String: Any] {
        let data = try await api(["profile"])
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = response["user"] as? [String: Any] else { throw LibraryError.unavailable }
        return user
    }

    func memberState() async throws -> (played: Set<String>, membership: StudioMembership?) {
        let user = try await profile()
        guard let owner = credential?.accountID, StudioPayload.identifier(user["tgId"]) == owner else {
            throw LibraryError.expired
        }
        return (Set(StudioPayload.played(user["played"])), StudioMembership(user: user))
    }

    func readSubscriptions() async throws -> [String: String] {
        let rows = try StudioPayload.rows(from: await api(["subscriptions"]))
        var subscriptions: [String: String] = [:]
        for row in rows where StudioPayload.flag(row["active"]) {
            if let feed = row["feed"] as? String, let id = row["id"] as? String { subscriptions[feed] = id }
        }
        return subscriptions
    }

    func episodes(for show: Show) async throws -> [Episode] {
        async let rss = Self.feedSeasons(at: show.feedURL, transport: feedTransport)
        let rows = try StudioPayload.rows(from: await api(["episodes", show.id]))
        var episodes = StudioPayload.episodes(rows, showID: show.id, paid: paid, guide: guide)
        let seasons = await rss
        try Task.checkCancellation()
        for index in episodes.indices {
            if let season = seasons[episodes[index].id] { episodes[index].season = season }
        }
        return episodes
    }

    private nonisolated static func feedSeasons(at url: URL?, transport: URLSession) async -> [String: Int] {
        guard let url, url.scheme?.lowercased() == "https", url.host != nil,
              let (data, response) = try? await transport.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [:] }
        return FeedSeasonParser.seasons(in: data)
    }

    func searchEpisodes(_ term: String) async throws -> [Episode] {
        try await searchCatalog(term).episodes
    }

    func searchCatalog(_ term: String) async throws -> StudioSearchResults {
        let data = try await api(["suggest"], query: [URLQueryItem(name: "name", value: term)])
        try Task.checkCancellation()
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = result["items"] as? [[String: Any]], let more = result["items2"] as? [[String: Any]]
        else { throw LibraryError.unavailable }
        let feeds = result["feeds"] as? [StudioPayload.Row] ?? []
        return StudioSearchResults(
            showIDs: Set(feeds.compactMap { StudioPayload.identifier($0["id"]) }),
            episodes: StudioPayload.episodes(items + more, showID: nil, paid: paid, guide: guide),
            titleMatches: Set(items.compactMap { StudioPayload.identifier($0["id"]) })
        )
    }

    func stream(for episode: Episode) async throws -> URL {
        guard !episode.locked else { throw LibraryError.locked }
        if let url = episode.streamURL { return url }
        let row = try await item(episode.id)
        guard !StudioPayload.locked(row, paid: paid, guide: guide) else { throw LibraryError.locked }
        guard let track = row["track"] as? String, let url = URL(string: track), url.scheme == "https" else { throw LibraryError.noAudio }
        return url
    }

    func episodeDescription(_ id: String) async throws -> String? {
        StudioPayload.description(in: try await item(id))
    }

    func comments(for item: String) async throws -> [EpisodeComment] {
        let rows = try StudioPayload.rows(from: await api(["itemComments", item]))
        var seen = Set<String>()
        return rows.compactMap { row in
            guard row["item"] as? String == item, row["public"] as? Bool == true,
                  row["active"] as? Bool != false,
                  let id = StudioPayload.identifier(row["id"]),
                  let text = row["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let timestamp = row["createdAt"] as? StudioPayload.Row,
                  let seconds = timestamp["_seconds"] as? Double, seen.insert(id).inserted else { return nil }
            let author = (row["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return EpisodeComment(id: id, author: author == "" ? nil : author,
                                  date: Date(timeIntervalSince1970: seconds), text: text)
        }
    }

    func sendComment(_ text: String, for item: String, isPublic: Bool, position: Double?,
                     account: String) async throws -> String {
        guard credential?.signedIn == true, credential?.accountID == account else { throw LibraryError.expired }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LibraryError.unavailable }
        let body = CommentSubmission(item: item, text: text, isPublic: isPublic,
                                     time: position.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        let data = try await api(["itemComments"], method: "POST", body: body)
        struct Receipt: Decodable { let success: Bool?; let comment: String }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard !receipt.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LibraryError.unavailable }
        if receipt.success == false { throw CommentRejection(message: receipt.comment) }
        return receipt.comment
    }

    func episode(id: String) async throws -> Episode {
        var row = try await item(id)
        // The item endpoint may omit the ID already present in the request URL.
        guard row["feed"] as? String != nil, row["name"] as? String != nil else { throw LibraryError.unavailable }
        row["id"] = id
        guard let episode = StudioPayload.episodes([row], showID: nil, paid: paid, guide: guide).first,
              episode.id == id else { throw LibraryError.unavailable }
        return episode
    }

    private func item(_ id: String) async throws -> StudioPayload.Row {
        let data = try await api(["items", id])
        guard let row = try JSONSerialization.jsonObject(with: data) as? StudioPayload.Row else {
            throw LibraryError.unavailable
        }
        if let returned = StudioPayload.identifier(row["id"]), returned != id { throw LibraryError.unavailable }
        if row["active"] as? Bool == false { throw LibraryError.removedResource }
        return row
    }

    func withCurrentAccess(_ episode: Episode) -> Episode {
        guard let access = episode.access else { return episode }
        var current = episode
        current.locked = !(access == .guide ? guide : paid)
        return current
    }

    func categoryShows(_ category: StudioCategory) async throws -> Set<String> {
        if let members = categoryMembers[category.id] { return members }
        let data = try await api(["tagsRelations"], query: [URLQueryItem(name: "tag", value: category.id)])
        let members = Set(try StudioPayload.rows(from: data).compactMap { row in
            row["active"] as? Bool == false ? nil : StudioPayload.identifier(row["feed"])
        })
        categoryMembers[category.id] = members
        return members
    }

    func recordPlay(feed: String, item: String, account: String) async throws {
        guard credential?.signedIn == true, credential?.accountID == account else { throw LibraryError.expired }
        do {
            _ = try await api(["plays"], method: "POST", body: ["feed": feed, "item": item])
        } catch LibraryError.removedResource {
            // Only a definitive removal on the POST itself can retire an unsent play.
            return
        }
    }

    func setPlayed(_ played: Bool, id: String) async throws {
        if played { _ = try await api(["played"], method: "POST", body: ["item": id]) }
        else { _ = try await api(["played", id], method: "DELETE") }
    }

    func setFollow(_ following: Bool, show: Show) async throws -> [String: String] {
        let before = try await readSubscriptions()
        let subscription = before[show.id]
        let alreadyFollowing = subscription != nil
        guard following != alreadyFollowing else { return before }
        do {
            if let subscription {
                _ = try await api(["subscriptions", subscription], method: "DELETE")
            } else {
                _ = try await api(["subscriptions"], method: "POST", body: ["feed": show.id])
            }
        } catch LibraryError.unavailable {
            // Studio can return a plain subscription ID labeled text/html.
            // Verify the mutation against the account before reporting failure.
        }
        let after = try await readSubscriptions()
        guard (after[show.id] != nil) == following else { throw LibraryError.unavailable }
        return after
    }
}

private final class FeedSeasonParser: NSObject, XMLParserDelegate {
    private var path: [String] = []
    private var field: String?
    private var value = ""
    private var guid: String?
    private var season: Int?
    private var seasons: [String: Int] = [:]

    static func seasons(in data: Data) -> [String: Int] {
        let reader = FeedSeasonParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        return parser.parse() && parser.parserError == nil ? reader.seasons : [:]
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        path.append(name)
        guard path.count == 4, path[0] == "rss", path[1] == "channel", path[2] == "item" else { return }
        if (name == "guid" && (namespaceURI ?? "").isEmpty) ||
            (name == "season" && namespaceURI == "http://www.itunes.com/dtds/podcast-1.0.dtd") {
            field = name
            value = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if field != nil { value += string }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if field != nil { value += String(decoding: data, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if path.count == 4, field == name {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "guid" { guid = trimmed } else { season = Int(trimmed) }
            field = nil
        } else if path == ["rss", "channel", "item"] {
            if let guid, !guid.isEmpty, let season, season > 0 { seasons[guid] = season }
            guid = nil
            season = nil
        }
        path.removeLast()
    }
}
