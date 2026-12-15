import SwiftUI

struct WatchCatalog: View {
    let route: WatchRoute
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @State private var hidesPlayed = true
    @State private var error: String?
    @State private var loading = true
    @State private var attempt = 0
    @State private var showingCache = false

    private var title: String {
        switch route {
        case .allShows: AppLocalization.string("All Shows")
        case .following: AppLocalization.string("Following")
        case .latest: AppLocalization.string("Latest Episodes")
        case .show: ""
        default: ""
        }
    }

    var body: some View {
        List {
            let hasShows = (route == .allShows && !library.shows.isEmpty) ||
                (route == .following && !library.followedShows.isEmpty)
            let hasRows = hasShows || (route == .latest && !library.feed.isEmpty) || hasArchive
            if loading && hasRows { WatchUpdateStatus(catalog: true) }
            if showingCache {
                Button("Offline · Try Again", systemImage: "wifi.slash") { attempt += 1 }.font(.caption)
            }
            if case .show(let show) = route {
                HStack {
                    WatchArt(address: show.artwork, size: 35)
                    Text(show.name).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    let follows = library.subscriptions[show.id] != nil
                    Button { Task { await library.toggle(show) } } label: {
                        Image(systemName: follows ? "heart.fill" : "heart").frame(minWidth: 36, minHeight: 40)
                    }
                    .disabled(!library.changing.isEmpty)
                    .accessibilityLabel(follows ? Text("Unfollow Show") : Text("Follow Show"))
                }.listRowBackground(Color.clear)
            }
            switch route {
            case .latest, .show: playedFilter
            default: EmptyView()
            }
            if hasRows { rows }
            if let error {
                Text(error)
                Button("Try Again") { attempt += 1 }
                NavigationLink("Open Downloaded", value: WatchRoute.downloaded)
                if error == LibraryError.expired.localizedDescription {
                    NavigationLink("Account", value: WatchRoute.account)
                }
            } else if loading && !hasRows {
                ProgressView().frame(maxWidth: .infinity)
            } else if !hasRows {
                rows
            }
        }
        .navigationTitle(title)
        .task(id: LoadID(route: route, session: ObjectIdentifier(library.session), attempt: attempt)) {
            loading = true; error = nil; showingCache = false
            if route == .latest { _ = library.restoreWatchArchives(library.followedShows) }
            if case .show(let show) = route { _ = library.restoreWatchArchives([show]) }
            do {
                if route == .allShows || route == .following || route == .latest { try await library.loadWatchShows() }
                if route != .allShows { try await library.loadWatchSubscriptions() }
                switch route {
                case .latest: try await library.loadArchive()
                case .show(let show): try await library.load(show)
                default: break
                }
                try Task.checkCancellation()
                loading = false
            } catch {
                guard !Task.isCancelled else { return }
                if error is URLError || error as? LibraryError == .unavailable {
                    switch route {
                    case .show(let show): showingCache = library.restoreWatchArchives([show])
                    case .latest: showingCache = library.restoreWatchArchives(library.followedShows)
                    default: showingCache = !library.shows.isEmpty
                    }
                }
                if !showingCache { self.error = LibraryError.message(for: error) }
                loading = false
            }
        }
    }

    private var hasArchive: Bool {
        guard case .show(let show) = route else { return false }
        return library.episodes[show.id] != nil
    }

    @ViewBuilder private var rows: some View {
        switch route {
        case .allShows:
            ForEach(library.shows) { WatchShowRow(show: $0) }
        case .following:
            if library.followedShows.isEmpty { emptySubscriptions }
            else { ForEach(library.followedShows.sorted(by: Show.alphabetical)) { WatchShowRow(show: $0) } }
        case .latest:
            if library.subscriptions.isEmpty { emptySubscriptions }
            else if library.feed.isEmpty { Text("No Episodes in Your Followed Shows") }
            episodeRows(library.feed, source: .latestEpisodes)
        case .show(let show):
            let episodes = library.episodes[show.id] ?? []
            if episodes.isEmpty { Text("No Episodes Yet") }
            episodeRows(episodes, source: .show(show.id))
        default: EmptyView()
        }
    }

    private var playedFilter: some View {
        Button {
            hidesPlayed.toggle()
        } label: {
            HStack(spacing: WatchEpisodeRow.artworkSpacing) {
                Image(systemName: hidesPlayed ? "checkmark.square.fill" : "square")
                    .foregroundStyle(hidesPlayed ? Color.purple : Color.secondary)
                    .frame(width: WatchEpisodeRow.artworkSize)
                Text("Hide Played Episodes")
                    .episodeTitle()
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityRepresentation { Toggle("Hide Played Episodes", isOn: $hidesPlayed) }
    }

    @ViewBuilder private func episodeRows(_ episodes: [Episode], source: QueueSource) -> some View {
        let visible = hidesPlayed ? episodes.filter { !player.isFinished($0) } : episodes
        if !episodes.isEmpty && visible.isEmpty {
            Text("All Episodes Played").font(.footnote).foregroundStyle(.secondary)
        }
        WatchEpisodeRows(episodes: visible, source: source)
    }

    @ViewBuilder private var emptySubscriptions: some View {
        Text("No Followed Shows")
        NavigationLink("Browse Shows", value: WatchRoute.allShows)
    }

    private struct LoadID: Hashable { let route: WatchRoute; let session: ObjectIdentifier; let attempt: Int }
}
