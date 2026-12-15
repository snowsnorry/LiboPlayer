import Foundation

private final class FixtureAPI: URLProtocol {
    static var requests: [String] = []
    private static var followed = true
    private static var played = true
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func requestBody() -> Data {
        if let data = request.httpBody { return data }
        let stream = request.httpBodyStream!
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 256)
        var data = Data()
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            precondition(count >= 0)
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override func startLoading() {
        let url = request.url!
        Self.requests.append(url.path)
        let bearer = request.value(forHTTPHeaderField: "Authorization")
        precondition(url.host == "play.libolibo.me" || url.host == "feeds.example.org")
        var status = 200
        var body = ""
        var headers = ["Content-Type": "application/json"]
        switch (request.httpMethod!, url.path) {
        case ("GET", "/"), ("GET", ""):
            precondition(bearer == nil)
            headers["Content-Type"] = "text/html"
            body = #"""
            <script>let feeds=[{"id":"show","name":"Show","top":true,"items":125,"url":"https://feeds.example.org/rss","descriptionShort":"Summary","descriptionFull":"Full description","pic_200":"cover","lastEpisode":{"_seconds":100}},{"id":"other","name":"Other","lastEpisode":{"_seconds":50}}]</script>
            <script>let fresh=[{"id":"first","feed":"show","createdAt":{"_seconds":210}},{"id":"second","feed":"show","createdAt":{"_seconds":200}},{"feed":"show","active":false,"createdAt":{"_seconds":500}}]</script>
            <script>let customBlocks=[{"id":"new","name":"Changing title","pic":"https://example.org/premiere.png","listing":[{"item":"b"},{"item":"a"},{"item":"b"}]}]</script>
            <script>let edChoice=[{"id":"paid","feed":"show","paid":true}]</script>
            <script>let seasons=[{"id":"investigation","name":"Investigation","feed":"show","season":4}]</script>
            <script>let tags=[{"id":"t","name":"Technology"},{"id":"t","name":"Technology"},{"id":"unused","name":"Hidden","active":false}]</script>
            """#
        case ("GET", "/rss"):
            precondition(bearer == nil && request.value(forHTTPHeaderField: "webAuthed") == nil)
            headers["Content-Type"] = "application/rss+xml"
            body = #"<rss xmlns:i="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><item><i:season>4</i:season><guid><![CDATA[a]]></guid></item><item><guid>c</guid></item></channel></rss>"#
        case ("GET", "/unavailable"):
            status = 503
        case ("POST", "/authPlayer"):
            precondition(bearer == nil)
            body = #"{"token":"guest-fixture"}"#
        case ("GET", "/api/profile"):
            switch bearer {
            case "Bearer expired-fixture":
                status = 302
                headers["Location"] = "/auth"
            case "Bearer slow-fixture":
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            case "Bearer member-fixture":
                precondition(request.value(forHTTPHeaderField: "webAuthed") == "true")
                body = #"{"user":{"tgId":123,"first_name":" Анна ","last_name":"Ли","username":"@annali","paid":true,"paidTill":{"_seconds":2000000000},"guide":false,"played":{"a":\#(Self.played),"b":false}}}"#
            case "Bearer guest-fixture":
                precondition(request.value(forHTTPHeaderField: "webAuthed") == nil)
                body = #"{"user":{"paid":false,"guide":false}}"#
            default: preconditionFailure("Unexpected fixture identity")
            }
        case ("GET", "/api/subscriptions"):
            body = Self.followed ? #"[{"feed":"show","id":"sub","active":true}]"# : "[]"
        case ("DELETE", "/api/subscriptions/sub"), ("POST", "/api/subscriptions"):
            precondition(bearer == "Bearer member-fixture")
            Self.followed = request.httpMethod == "POST"
            headers["Content-Type"] = "text/html; charset=utf-8"
            body = Self.followed ? "sub" : "OK"
        case ("GET", "/api/tagsRelations"):
            precondition(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "t")
            body = #"[{"feed":"show"},{"feed":"show"},{"feed":"other","active":false}]"#
        case ("GET", "/api/items/malformed"):
            body = #"{"unexpected":true}"#
        case ("GET", "/api/items/removed"):
            status = 410
        case ("GET", "/api/items/hidden"):
            status = 404
        case ("GET", "/api/items/a"):
            body = #"{"feed":"show","name":"A","paid":true,"track":"https://example.org/audio","description":"<p>Complete notes</p>"}"#
        case ("GET", "/api/itemComments/a"):
            precondition(bearer == "Bearer member-fixture" || bearer == "Bearer guest-fixture")
            precondition(request.value(forHTTPHeaderField: "webAuthed") == (bearer == "Bearer member-fixture" ? "true" : nil))
            body = #"""
            [
              {"id":"c","item":"a","text":"First\nline","public":true,"username":" Ada ","createdAt":{"_seconds":10}},
              {"id":"p","item":"a","text":"Private","public":false,"createdAt":{"_seconds":9}},
              {"id":"d","item":"a","text":"Hidden","public":true,"active":false,"createdAt":{"_seconds":8}},
              {"id":"b","item":"a","text":"<i>text</i>","public":true,"username":null,"createdAt":{"_seconds":7}},
              {"id":"b","item":"a","text":"Duplicate","public":true,"createdAt":{"_seconds":7}},
              {"id":"z","item":"other","text":"Other","public":true,"createdAt":{"_seconds":1}}
            ]
            """#
        case ("GET", "/api/itemComments/empty"):
            body = "[]"
        case ("POST", "/api/itemComments"):
            precondition(bearer == "Bearer member-fixture")
            precondition(request.value(forHTTPHeaderField: "webAuthed") == "true")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let payload = try! JSONSerialization.jsonObject(with: requestBody()) as! [String: Any]
            precondition(payload.count == 5 && payload["new"] as? Bool == true)
            precondition(payload["text"] as? String == "Спасибо!\n🎧")
            switch payload["item"] as? String {
            case "a":
                precondition(payload["public"] as? Bool == false && payload["time"] is NSNull)
                body = #"{"comment":"Спасибо"}"#
            case "public":
                precondition(payload["public"] as? Bool == true && payload["time"] as? Double == 15.75)
                body = #"{"success":true,"comment":"OK"}"#
            case "rejected": body = #"{"success":false,"comment":"Ошибка"}"#
            case "expired": status = 401
            case "empty": body = "{}"
            default: preconditionFailure("Unexpected comment")
            }
        case ("GET", "/api/episodes/show"):
            body = #"[{"id":"a","name":"A","paid":true,"season":2,"seasonName":" Second season ","length":"65","track":"https://example.org/audio","createdAt":{"_seconds":300},"description":" <p>About A</p> "},{"id":"a"},{"active":false,"id":"b"},{"id":"c","paid":true,"audioguide":true,"description":" "}]"#
        case ("GET", "/api/episodes/other"):
            body = #"[{"id":"d","name":"New release","createdAt":{"_seconds":400}}]"#
        case ("GET", "/api/suggest"):
            precondition(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "one & two")
            body = #"{"feeds":[{"id":"show"}],"items":[{"id":"a","feed":"show"}],"items2":[{"id":"a","feed":"show"},{"id":"b","feed":"other","description":"one & two"}]}"#
        case ("POST", "/api/plays"):
            precondition(bearer == "Bearer member-fixture")
            precondition(request.value(forHTTPHeaderField: "webAuthed") == "true")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let payload = try! JSONDecoder().decode([String: String].self, from: requestBody())
            precondition(payload.count == 2 && payload["feed"] == "show")
            headers["Content-Type"] = "text/html; charset=utf-8"
            switch payload["item"] {
            case "a": body = "play-id"
            case "login": body = "<html>Sign in</html>"
            case "offline": status = 503
            case "removed": status = 410
            default: preconditionFailure("Unexpected play")
            }
        case ("POST", "/api/played"), ("DELETE", "/api/played/a"):
            Self.played = request.httpMethod == "POST"
            precondition(bearer == "Bearer member-fixture")
            status = 204
        default: preconditionFailure("Unexpected fixture request")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@main
struct StudioSessionChecks {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureAPI.self]
        let transport = URLSession(configuration: config)
        let session = StudioSession(transport: transport, feedTransport: transport)
        let member = StudioCredential(token: "member-fixture", signedIn: true)
        let watch = StudioSession(transport: transport)
        let played = try await watch.startSession(using: member)
        precondition(played == ["a"] && watch.isAvailable && FixtureAPI.requests == ["/api/profile"])
        let page = try await watch.publicPage()
        let sections = try StudioPayload.watchHome(from: page)
        precondition(FixtureAPI.requests.count == 2 && sections.showCount == 2 && sections.topIDs == ["show"])
        precondition(sections.selections.first?.episodeIDs == ["b", "a"])
        precondition(sections.editors.first.map { !watch.withCurrentAccess($0).locked } == true)
        do { _ = try StudioPayload.watchHome(from: Data("<html>Unavailable</html>".utf8)); preconditionFailure() }
        catch LibraryError.unavailable {}
        let confirmed = try await session.validateMember(member)
        precondition(confirmed.accountID == "123")
        var wrong = member
        wrong.accountID = "another-member"
        do { _ = try await session.validateMember(wrong); preconditionFailure("Accepted mismatching tgId") }
        catch LibraryError.expired {}
        let catalog = try await session.catalog(using: member)
        try await checkComments(session)
        do { _ = try await session.episode(id: "malformed"); preconditionFailure("Accepted malformed item") }
        catch LibraryError.unavailable {}
        do { _ = try await session.episode(id: "removed"); preconditionFailure("Accepted deleted item") }
        catch LibraryError.removedResource {}
        do { _ = try await session.episode(id: "hidden"); preconditionFailure("Accepted ambiguous item") }
        catch LibraryError.missingResource {}
        let withImplicitID = try await session.episode(id: "a")
        precondition(withImplicitID.id == "a")
        precondition(catalog.account == "123" && catalog.played == ["a"] && catalog.subscriptions["show"] == "sub")
        let home = session.home
        precondition(home.selections.first?.title == "Changing title" && home.selections.first?.episodeIDs == ["b", "a"])
        precondition(home.selections.first?.artwork == "https://example.org/premiere.png")
        precondition(home.weekly.map(\.id) == ["second", "first"] && home.editors.first?.id == "paid")
        precondition(home.topIDs == ["show"] && home.investigations.first?.season == 4)
        checkInvestigation(home.investigations[0])
        let show = catalog.shows[0]
        precondition(show.episodeCount == 125 && catalog.shows[1].episodeCount == nil)
        precondition(session.credential?.accountID == "123")
        precondition(session.credential?.profile?.name == "Анна Ли")
        precondition(session.credential?.profile?.username == "annali")
        let dated = StudioMembership.active(until: Date(timeIntervalSince1970: 2_000_000_000), custom: false)
        precondition(session.credential?.profile?.membership == dated)
        precondition(dated.telegramURL?.absoluteString == "https://telegram.me/tribute/app?startapp=lL2ZvbGxvd2VyL3N1YnNjcmlwdGlvbnM=")
        precondition(StudioMembership(user: ["paid": true, "paidTill": "2033-05-18T03:33:20.000Z"]) == dated)
        precondition(StudioMembership(user: ["paid": true, "paidTill": 2_000_000_000_000]) == dated)
        precondition(StudioMembership(user: ["paid": true, "paidTill": "unknown"]) == .active(until: nil, custom: false))
        precondition(StudioMembership(user: ["paid": true, "forcePaid": true]) == .permanent)
        precondition(StudioMembership.permanent.telegramURL == nil)
        precondition(StudioMembership(user: ["paid": true, "customPaid": true]) == .active(until: nil, custom: true))
        precondition(StudioMembership.active(until: nil, custom: true).telegramURL == nil)
        precondition(StudioMembership(user: ["paid": false]) == .inactive)
        precondition(StudioMembership.inactive.telegramURL?.absoluteString == "https://telegram.me/tribute/app?startapp=s1vK")
        let oldProfile = try JSONDecoder().decode(StudioProfile.self, from: Data(#"{"name":"Анна"}"#.utf8))
        precondition(oldProfile.membership == nil && StudioMembership(user: [:]) == nil)
        let legacy = try JSONDecoder().decode(StudioCredential.self, from:
            Data(#"{"token":"old","signedIn":true,"accountID":"123"}"#.utf8))
        precondition(legacy.profile == nil && legacy.signedIn)
        let recent = Show.recentlyUpdated(catalog.shows, archives: [:])
        precondition(recent.map(\.id) == ["show"] && recent.first?.lastEpisode == 210)
        precondition(catalog.categories.map(\.name) == ["Technology"])
        let members = try await session.categoryShows(catalog.categories[0])
        precondition(members == ["show"])
        let rows = try await session.episodes(for: show)
        precondition(rows.count == 2 && rows[0].duration == 65 && rows[0].streamURL != nil && rows[1].locked)
        precondition(rows[0].description == "<p>About A</p>" && rows[1].description == nil)
        precondition(show.shortDescription == "Summary" && show.fullDescription == "Full description")
        precondition(rows[0].season == 4)
        var unavailableFeed = show
        unavailableFeed.feedURL = URL(string: "https://feeds.example.org/unavailable")
        let fallback = try await session.episodes(for: unavailableFeed)
        precondition(fallback[0].season == 2)
        precondition(rows[1].season == nil)
        for (selection, ids): (EpisodeQuery.Season?, [String]) in [
            (nil, ["a", "c"]), (.numbered(4), ["a"]), (.other, ["c"])
        ] {
            let query = EpisodeQuery(season: selection)
            precondition(query.results(in: rows, isFinished: { _ in false }).map(\.id) == ids)
        }
        func numbered(_ n: Int, _ date: Int, season: Int? = nil) -> StudioPayload.Row {
            var row: StudioPayload.Row = ["id": String(date), "episode": n, "createdAt": ["_seconds": date]]
            row["season"] = season
            return row
        }
        let gaps = [numbered(2, 30), numbered(1, 20, season: 10), numbered(1, 10),
                    numbered(3, 40, season: 10), numbered(4, 50)]
        let filled = StudioPayload.episodes(gaps, showID: "show", paid: false, guide: false)
        precondition(filled.map(\.season) == [10, 10, nil, 10, nil])
        let other = catalog.shows[1]
        let archives = [show.id: rows.sorted(by: Episode.precedes), other.id: try await session.episodes(for: other)]
        let items = Dictionary(uniqueKeysWithValues: archives.values.flatMap { $0 }.map { ($0.id, $0) })
        func premiereShow(_ ids: [String], shows: [Show] = catalog.shows) -> Show? {
            StudioHome.Selection(id: "premiere", title: "Premiere", episodeIDs: ids)
                .commonShow(in: items) { episode in shows.first { $0.id == episode.showID } }
        }
        precondition(premiereShow(["a", "c"]) == show && premiereShow(["d"]) == other)
        precondition(premiereShow(["a", "d"]) == nil && premiereShow(["a", "missing"]) == nil)
        precondition(premiereShow([]) == nil && premiereShow(["a"], shows: []) == nil)
        let updated = Show.recentlyUpdated(catalog.shows, archives: archives)
        precondition(updated.map(\.id) == [other.id, show.id] && updated.compactMap(\.lastEpisode) == [400, 300])
        precondition(Show.recentlyUpdated([show], archives: [show.id: []]).isEmpty)
        let unfollowed = try await session.setFollow(false, show: show)
        let followed = try await session.setFollow(true, show: show)
        precondition(unfollowed.isEmpty && followed["show"] == "sub")
        // A successful HTTP response alone cannot consume a guest follow.
        do {
            _ = try await session.setFollow(true, show: other)
            preconditionFailure("Accepted a follow missing from the account")
        } catch LibraryError.unavailable {}
        let stub = Episode(id: "a", showID: show.id, name: "A", published: 0, duration: 0,
                           locked: false, played: false, artwork: nil, track: nil)
        let stream = try await session.stream(for: stub)
        precondition(stream.scheme == "https")
        let matches = try await session.searchEpisodes("one & two")
        precondition(matches.map(\.id) == ["a", "b"] && matches[0].description == nil)
        let catalogMatches = try await session.searchCatalog("one & two")
        precondition(catalogMatches.showIDs == ["show"] && catalogMatches.titleMatches == ["a"])
        precondition(catalogMatches.episodes == matches)
        let description = try await session.episodeDescription(matches[0].id)
        precondition(description == "<p>Complete notes</p>")
        try await session.setPlayed(false, id: "a")
        try await session.recordPlay(feed: "show", item: "a", account: "123")
        try await session.recordPlay(feed: "show", item: "removed", account: "123")
        for item in ["login", "offline"] {
            do {
                try await session.recordPlay(feed: "show", item: item, account: "123")
                preconditionFailure("Accepted an unsuccessful play")
            } catch LibraryError.unavailable {}
        }
        do {
            try await session.recordPlay(feed: "show", item: "a", account: "other")
            preconditionFailure("Sent another member's play")
        } catch LibraryError.expired {}
        let cleared = try await session.memberState()
        precondition(cleared.played.isEmpty && cleared.membership == dated)
        try await session.setPlayed(true, id: "a")
        let restored = try await session.memberState()
        precondition(restored.played == ["a"])
        do {
            _ = try await session.catalog(using: StudioCredential(token: "expired-fixture", signedIn: true))
            preconditionFailure("Rejected member session silently became a guest")
        } catch LibraryError.expired {}
        do {
            _ = try await session.catalog(using: StudioCredential(token: "slow-fixture", signedIn: false))
            preconditionFailure("A timeout must preserve the guest credential")
        } catch let error as URLError { precondition(error.code == .timedOut) }
        let guest = try await session.catalog(using: StudioCredential(token: "expired-fixture", signedIn: false))
        precondition(guest.account == nil && session.credential?.token == "guest-fixture")
        let comments = try await session.comments(for: "a")
        precondition(comments.map(\.id) == ["c", "b"])
        do {
            _ = try await session.sendComment("text", for: "a", isPublic: false, position: nil, account: "123")
            preconditionFailure("Sent a comment as a guest")
        } catch LibraryError.expired {}
        do {
            try await session.recordPlay(feed: "show", item: "a", account: "123")
            preconditionFailure("Sent a member's play as a guest")
        } catch LibraryError.expired {}
        precondition(session.credential?.profile == nil)
        let guestRows = try await session.episodes(for: show)
        precondition(guestRows[0].locked && guestRows[0].streamURL == nil)
        print("Native catalog, categories, episodes, search, playback marks and credential expiry checks passed.")
    }

    @MainActor private static func checkComments(_ session: StudioSession) async throws {
        let comments = try await session.comments(for: "a")
        precondition(comments.map(\.id) == ["c", "b"])
        precondition(comments[0].author == "Ada" && comments[0].date.timeIntervalSince1970 == 10)
        precondition(comments[0].text == "First\nline" && comments[1].author == nil && comments[1].text == "<i>text</i>")
        let empty = try await session.comments(for: "empty")
        precondition(empty.isEmpty)
        func send(_ id: String, _ position: Double? = nil, account: String = "123") async throws -> String {
            try await session.sendComment("Спасибо!\n🎧", for: id, isPublic: id == "public", position: position, account: account)
        }
        for position: Double? in [nil, 0, -.infinity] {
            let message = try await send("a", position)
            precondition(message == "Спасибо")
        }
        let acknowledgement = try await send("public", 15.75)
        precondition(acknowledgement == "OK")
        do { _ = try await send("a", account: "456"); preconditionFailure("Wrong account") }
        catch LibraryError.expired {}
        do {
            _ = try await session.sendComment(" \n ", for: "a", isPublic: false, position: nil, account: "123")
            preconditionFailure("Blank comment")
        } catch LibraryError.unavailable {}
        for id in ["empty", "rejected"] {
            do { _ = try await send(id); preconditionFailure("Invalid receipt") }
            catch is DecodingError where id == "empty" {}
            catch let rejection as CommentRejection where id == "rejected" { precondition(rejection.message == "Ошибка") }
        }
        do { _ = try await send("expired"); preconditionFailure("Expired session") }
        catch LibraryError.expired {}
        precondition(!session.isAvailable)
        _ = try await session.catalog(using: session.credential)
    }

    private static func checkInvestigation(_ investigation: StudioHome.Investigation) {
        func part(_ id: String, _ date: Double, _ number: Int? = nil) -> Episode {
            Episode(id: id, showID: investigation.showID, name: id, published: date, duration: 60,
                    locked: false, played: false, artwork: nil, season: investigation.season, episodeNumber: number)
        }
        var third = part("a", 30, 3)
        third.studioSeasonID = investigation.id
        third.season = nil
        var unrelated = part("other", 30)
        unrelated.studioSeasonID = "another-season"
        let archive = [third, part("z", 30, 1), part("c", 30, 2), part("b", 30, 2),
                       part("trailer", 10), unrelated, part("extra-b", 40), part("extra-a", 40)]
        let expected = ["trailer", "z", "b", "c", "a", "extra-a", "extra-b"]
        precondition(investigation.orderedEpisodes(in: archive).map(\.id) == expected)
        let cached = archive.reversed().map(\.offlineMetadata)
        precondition(investigation.orderedEpisodes(in: cached).map(\.id) == expected)
    }
}
