import SwiftUI

private enum LibraryTab: String, CaseIterable, Codable {
    case home, library, search
    var title: LocalizedStringResource {
        switch self { case .home: "Home"; case .library: "Library"; case .search: "Search" }
    }
    var icon: String {
        switch self { case .home: "house"; case .library: "rectangle.stack"; case .search: "magnifyingglass" }
    }
}

enum LibraryRoute: Hashable {
    case homeSection(HomeSection)
    case section(LibrarySection)
    case show(Show)
    case episode(Episode, QueueSource, context: EpisodeListContext? = nil)

    var filterKey: String? {
        switch self {
        case .show(let show): "show." + show.id
        case .section(let section): "section." + section.rawValue
        case .episode, .homeSection: nil
        }
    }

    var reference: ScreenReference {
        switch self {
        case .homeSection(let section): .homeSection(section)
        case .section(let section): .section(section)
        case .show(let show): .show(show.id)
        case .episode(let episode, let source, let context): .episode(episode.id, show: episode.showID, source: source, context: context)
        }
    }
}

enum ScreenReference: Codable, Equatable {
    case homeSection(HomeSection)
    case section(LibrarySection)
    case show(String)
    case episode(String, show: String, source: QueueSource, context: EpisodeListContext? = nil)
}

private struct LastScreen: Codable, Equatable {
    enum Panel: String, Codable { case player, profile }
    var tab = LibraryTab.home
    var path: [ScreenReference] = []
    var query = ""
    var filters: [String: EpisodeQuery]?
    var panel: Panel?
}

private extension View {
    @ViewBuilder func signInDialog<Dialog: View>(isPresented: Binding<Bool>, onDismiss: @escaping () -> Void,
                                                   @ViewBuilder content: @escaping () -> Dialog) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        } else {
            sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
        }
    }

    @ViewBuilder func tabRootTitle(_ title: LocalizedStringResource) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            navigationTitle(Text(verbatim: "")).navigationBarTitleDisplayMode(.inline)
                .floatingNavigationBar()
        } else {
            screenTitle(Text(title))
        }
    }
}

private struct GuestLibraryOffer: View {
    let name: String?
    let transfer: () -> Void
    let later: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Add guest library to your account?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let name { Text(verbatim: name).font(.headline) }
                Text("Add saved episodes, followed shows, listening history and downloads.")
                Button("Add to Account", action: transfer)
                    .padding(.top, 8)
                Button("Later", role: .cancel, action: later)
            }
            .font(.body)
            .buttonStyle(AccountDialogButtonStyle())
            .multilineTextAlignment(.center)
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemBackground))
    }
}

struct LibraryScreen: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.scenePhase) private var phase
    @State private var tab = LibraryTab.home
    @State private var path = [LibraryRoute]()
    @State private var libraryPath = [LibraryRoute]()
    @State private var searchPath = [LibraryRoute]()
    @State private var navigationOwner: String?
    @State private var restoredKey: String?
    @State private var completedLoginSession: String?
    @State private var guestOfferSession: String?
    @State private var login = false
    @State private var showingProfile = false
    @State private var signInAfterProfile = false
    @State private var archiveError: String?
    @State private var archiveRetry = 0
    @State private var filters: [LibraryTab: [String: EpisodeQuery]] = [:]
    @State private var showSearch = ""
    @State private var catalogSearch = ""

    var body: some View {
        tabsWithPlayer
            .task {
                guard !library.ready else { return }
                await library.refresh(quietIfCached: true)
            }
            .task(id: ArchiveKey(session: ObjectIdentifier(library.session), shows: library.subscriptions.keys.sorted(), retry: archiveRetry)) {
                archiveError = nil
                do {
                    try await library.loadArchive()
                    await player.prepareRestoredContinuation()
                }
                catch { if !Task.isCancelled { archiveError = LibraryError.message(for: error) } }
            }
            .task(id: phase == .active ? library.account : nil) {
                if phase == .active { await player.refreshListeningWhileActive() }
            }
            .task(id: HomeLoadKey(session: ObjectIdentifier(library.session), positions: Set(player.history.positions.keys))) {
                player.useAccount()
                await library.loadHomeItems(history: player.history)
            }
            .task(id: screenKey) { await restoreScreen() }
            .onChange(of: lastScreen) { _, screen in
                if restoredKey == screenKey { saveScreen(screen) }
            }
            .onChange(of: phase) { _, phase in if phase != .active { player.save(publish: player.playing) } }
            .sheet(isPresented: Binding(get: { player.expanded }, set: { player.expanded = $0 })) { PlayerSheet().presentationDragIndicator(.visible) }
            .sheet(isPresented: $showingProfile, onDismiss: {
                if signInAfterProfile {
                    signInAfterProfile = false
                    login = library.needsReauthentication
                }
            }) {
                AccountProfileScreen {
                    signInAfterProfile = true
                    showingProfile = false
                }
            }
            .sheet(isPresented: guestOfferPresented) {
                if let session = guestOfferSession {
                    GuestLibraryOffer(name: library.profile?.name, transfer: {
                        guestOfferSession = nil
                        Task {
                            guard library.currentCredential?.sessionID == session else { return }
                            await library.importGuestLibrary()
                        }
                    }, later: {
                        guestOfferSession = nil
                    })
                }
            }
            .signInDialog(isPresented: $login, onDismiss: {
                guestOfferSession = completedLoginSession
                completedLoginSession = nil
                if !library.ready { Task { await library.refresh() } }
            }) {
                SignInPage { completedLoginSession = $0 }
            }
            .alert("Libo/Libo", isPresented: Binding(get: { library.message != nil || player.message != nil },
                   set: { if !$0 { library.message = nil; player.message = nil } })) {
                Button("Close", role: .cancel) {}
            } message: { Text(player.message ?? library.message ?? "") }
            .tint(.accentColor)
    }

    private var guestOfferPresented: Binding<Bool> {
        Binding(get: {
            guard let guestOfferSession, library.currentCredential?.sessionID == guestOfferSession else { return false }
            return library.hasGuestData && !login && !showingProfile && !player.expanded
                && library.message == nil && player.message == nil
        }, set: { presented in
            if !presented { guestOfferSession = nil }
        })
    }

    @ViewBuilder private var tabsWithPlayer: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            if #available(iOS 18.0, *) {
                modernTabs
                    .safeAreaInset(edge: .bottom, spacing: 0) { padPlayer }
            } else {
                legacyTabs
            }
        } else if #available(iOS 26.1, *) {
            floatingTabs.tabViewBottomAccessory(isEnabled: player.hasPlayer) { MiniPlayerAccessory() }
        } else if #available(iOS 26.0, *) {
            if player.hasPlayer {
                floatingTabs.tabViewBottomAccessory { MiniPlayerAccessory() }
            } else {
                floatingTabs
            }
        } else {
            legacyTabs
        }
    }

    private var legacyTabs: some View {
        TabView(selection: $tab) {
            ForEach(LibraryTab.allCases, id: \.self) { item in
                screen(for: item)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if UIDevice.current.userInterfaceIdiom == .pad {
                            padPlayer
                        } else if player.hasPlayer {
                            MiniPlayer(inline: false)
                                .padding(.vertical, 4)
                                .background(.regularMaterial)
                        }
                    }
                    .tabItem { Label { Text(item.title) } icon: { Image(systemName: item.icon) } }
                    .tag(item)
            }
        }
    }

    @ViewBuilder private var padPlayer: some View {
        if let episode = player.current {
            PadMiniPlayer(episode: episode, openDetails: {
                navigationPath(for: tab).wrappedValue.append(.episode(episode, player.source))
            }, openShow: { show in
                navigationPath(for: tab).wrappedValue.append(.show(show))
            })
        } else if player.hasPlayer {
            MiniPlayer(inline: false).padding(.horizontal)
        }
    }

    @available(iOS 26.0, *)
    private var floatingTabs: some View {
        modernTabs.tabBarMinimizeBehavior(.onScrollDown)
    }

    @available(iOS 18.0, *)
    private var modernTabs: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: LibraryTab.home.icon, value: LibraryTab.home) { screen(for: .home) }
            Tab("Library", systemImage: LibraryTab.library.icon, value: LibraryTab.library) { screen(for: .library) }
            Tab("Search", systemImage: LibraryTab.search.icon, value: LibraryTab.search, role: .search) { screen(for: .search) }
        }
    }

    private func navigationPath(for item: LibraryTab) -> Binding<[LibraryRoute]> {
        switch item {
        case .home: $path
        case .library: $libraryPath
        case .search: $searchPath
        }
    }

    private func episodeQuery(for tab: LibraryTab, key: String) -> Binding<EpisodeQuery> {
        Binding(get: { filters[tab]?[key] ?? EpisodeQuery() }, set: { query in
            let stored = query == EpisodeQuery() ? nil : query
            guard filters[tab]?[key] != stored else { return }
            filters[tab, default: [:]][key] = stored
        })
    }

    private func screen(for item: LibraryTab) -> some View {
        NavigationStack(path: navigationPath(for: item)) {
            tabRoot(for: item)
                .navigationDestination(for: LibraryRoute.self) { route in
                    switch route {
                    case .homeSection(.allShows):
                        AllShowsScreen(query: $showSearch) { path.append(.show($0)) }
                    case .homeSection(let section):
                        HomePage(section: section, navigate: { path.append($0) })
                    case .show(let show):
                        ShowScreen(episodeQuery: episodeQuery(for: item, key: "show." + show.id), show: show) { episode, context in
                            navigationPath(for: item).wrappedValue.append(.episode(episode, .show(show.id), context: context))
                        }
                    case .episode(let episode, let source, let context):
                        EpisodeDetails(episode: episode, source: source, context: context) { show in
                            navigationPath(for: item).wrappedValue.append(.show(show))
                        }
                    case .section(let section):
                        Group {
                            switch section {
                            case .following: followedShowsGrid
                            case .saved, .downloaded:
                                CollectionEpisodes(query: episodeQuery(for: item, key: "section." + section.rawValue), section: section, openDetails: {
                                    libraryPath.append(.episode($0, section == .saved ? .saved : .downloaded, context: $1))
                                }, openShow: { libraryPath.append(.show($0)) })
                            }
                        }.screenTitle(Text(section.title), besideBackButtonOnPad: true)
                    }
                }
        }
        .onChange(of: navigationPath(for: item).wrappedValue) { previous, current in
            let removed = Set(previous.compactMap(\.filterKey)).subtracting(current.compactMap(\.filterKey))
            for key in removed { filters[item]?[key] = nil }
        }
    }

    @ViewBuilder private func tabRoot(for item: LibraryTab) -> some View {
        switch item {
        case .home:
            Group {
                if library.ready {
                    HomePage(section: nil, navigate: { path.append($0) })
                } else { catalogLoading }
            }
            .tabRootTitle(item.title)
            .toolbar { profileToolbarItem }
        case .library:
            LibraryHome(query: episodeQuery(for: item, key: "library"), archiveError: archiveError, retryArchive: { archiveRetry += 1 },
                        browseShows: browseShows, profileButton: profileButton,
                        openDetails: { libraryPath.append(.episode($0, .latestEpisodes, context: $1)) },
                        openSection: { libraryPath.append(.section($0)) }, openShow: { libraryPath.append(.show($0)) })
        case .search:
            Group {
                if library.ready {
                    EpisodeSearchScreen(query: $catalogSearch, openShow: { searchPath.append(.show($0)) },
                                        openDetails: { searchPath.append(.episode($0, .search, context: $1)) })
                }
                else { catalogLoading }
            }
            .tabRootTitle(item.title)
            .toolbar { profileToolbarItem }
        }
    }

    private var profileToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) { profileButton }
    }

    private var profileButton: some View {
        Button {
            if library.isSignedIn { showingProfile = true }
            else { login = true }
        } label: {
            Image(systemName: library.isSignedIn ? "person.crop.circle.fill" : "person.crop.circle.badge.plus")
                .foregroundStyle(.blue)
        }
        .accessibilityLabel(library.isSignedIn ? Text("Libo/Libo Account") : Text("Sign in with Telegram"))
    }

    @ViewBuilder private var catalogLoading: some View {
        if library.busy { ProgressView("Loading shows…") }
        else { Button("Load Shows") { Task { await library.refresh() } } }
    }

    @ViewBuilder private var followedShowsGrid: some View {
        if !library.ready && library.followedShows.isEmpty { catalogLoading }
        else if library.followedShows.isEmpty {
            ContentUnavailableView { Label("No Followed Shows", systemImage: "heart") }
                actions: { Button("Browse Shows", action: browseShows) }
        } else {
            ScrollView {
                ShowGrid(shows: library.followedShows.sorted(by: Show.alphabetical)) { libraryPath.append(.show($0)) }
            }.refreshable { await library.refresh() }
        }
    }

    private var screenKey: String {
        "lastScreen.v1." + (library.storageOwner.map { "account." + $0 } ?? "guest")
    }

    private var lastScreen: LastScreen {
        LastScreen(tab: tab, path: navigationPath(for: tab).wrappedValue.map(\.reference),
                   query: tab == .search ? catalogSearch : tab == .home ? showSearch : "",
                   filters: filters[tab], panel: showingProfile ? .profile : player.expanded ? .player : nil)
    }

    private func saveScreen(_ screen: LastScreen) {
        if let data = try? JSONEncoder().encode(screen) { UserDefaults.standard.set(data, forKey: screenKey) }
    }

    private func restoreScreen() async {
        let key = screenKey
        guard restoredKey != key else { return }
        if navigationOwner != key {
            if navigationOwner != nil {
                filters = [:]
                path = []
                libraryPath = []
                searchPath = []
                tab = .home
                catalogSearch = ""
                showSearch = ""
                showingProfile = false
            }
            navigationOwner = key
            restoredKey = nil
            player.useAccount()
        }
        let initial = lastScreen
        let data = UserDefaults.standard.data(forKey: key)
        var screen = LastScreen()
        if let data {
            if let saved = try? JSONDecoder().decode(LastScreen.self, from: data) { screen = saved }
            else if var legacy = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    legacy["tab"] as? String == "allShows" {
                legacy["tab"] = LibraryTab.home.rawValue
                if let updated = try? JSONSerialization.data(withJSONObject: legacy),
                   var saved = try? JSONDecoder().decode(LastScreen.self, from: updated) {
                    saved.path.insert(.homeSection(.allShows), at: 0)
                    screen = saved
                }
            }
        }
        var routes: [LibraryRoute] = []
        do {
            if !library.ready && (screen.tab == .search || screen.path.contains(.section(.following))) {
                _ = try await library.sessionForRequest()
            }
            for reference in screen.path {
                try Task.checkCancellation()
                routes.append(try await resolve(reference, tab: screen.tab))
            }
            if screen.panel == .profile && !library.isSignedIn || screen.panel == .player && !player.hasPlayer {
                throw LibraryError.missingResource
            }
        } catch {
            screen = LastScreen()
            routes = []
        }
        guard !Task.isCancelled, key == screenKey else { return }
        restoredKey = key
        // A tab or screen chosen while the catalog was loading takes precedence.
        guard lastScreen == initial, !login else { saveScreen(lastScreen); return }
        filters[screen.tab] = screen.filters
        tab = screen.tab
        navigationPath(for: tab).wrappedValue = routes
        if tab == .search { catalogSearch = screen.query }
        if tab == .home { showSearch = screen.query }
        showingProfile = screen.panel == .profile
        player.expanded = screen.panel == .player
        saveScreen(screen)
    }

    private func resolve(_ reference: ScreenReference, tab: LibraryTab) async throws -> LibraryRoute {
        switch reference {
        case .homeSection(let section):
            guard tab == .home else { throw LibraryError.missingResource }
            let session = try await library.sessionForRequest()
            guard section.exists(in: session.home) else { throw LibraryError.missingResource }
            return .homeSection(section)
        case .section(let section):
            guard tab == .library else { throw LibraryError.missingResource }
            return .section(section)
        case .show(let id):
            return .show(try await loadedShow(id))
        case .episode(let id, let showID, let source, let context):
            if let local = (library.savedEpisodes + library.collection.downloaded).first(where: { $0.id == id }) {
                return .episode(local, source, context: context)
            }
            _ = try await loadedShow(showID)
            guard let episode = library.episodes[showID]?.first(where: { $0.id == id }) else {
                throw LibraryError.missingResource
            }
            return .episode(episode, source, context: context)
        }
    }

    private func loadedShow(_ id: String) async throws -> Show {
        if !library.ready { _ = try await library.sessionForRequest() }
        guard let show = library.shows.first(where: { $0.id == id }) else { throw LibraryError.missingResource }
        try await library.load(show)
        return show
    }

    private func browseShows() {
        path = [.homeSection(.allShows)]
        tab = .home
    }

    private struct HomeLoadKey: Equatable { let session: ObjectIdentifier; let positions: Set<String> }
    private struct ArchiveKey: Equatable { let session: ObjectIdentifier; let shows: [String]; let retry: Int }
}

private struct AllShowsScreen: View {
    @Environment(PodcastLibrary.self) private var library
    @Binding var query: String
    let openShow: (Show) -> Void
    @State private var search = CatalogSearchSession()

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shows = term.isEmpty ? library.shows : library.shows.filter { $0.name.localizedStandardContains(term) }
        return ScrollView {
            ShowGrid(shows: shows, openShow: openShow)
                .padding(.bottom, 24)
                .id(CatalogScrollAnchor.top)
        }
        .overlay {
            if !term.isEmpty && shows.isEmpty { ContentUnavailableView.search(text: term) }
        }
        .refreshable { await library.refresh() }
        .modifier(CatalogSearchPanel(text: $query, query: query, prompt: "Search show titles", search: $search))
        .toolbar {
            if !search.isPresented {
                ToolbarItem(placement: .topBarTrailing) {
                    CatalogSearchButton(prompt: "Search show titles") { search.open() }
                }
            }
        }
        .screenTitle(Text("All Shows"), besideBackButtonOnPad: true)
    }
}

private struct ShowScreen: View {
    @Environment(PodcastLibrary.self) private var library
    @Binding var episodeQuery: EpisodeQuery
    let show: Show
    let openDetails: (Episode, EpisodeListContext) -> Void
    @State private var search = CatalogSearchSession()
    @State private var loadError: String?
    @State private var retry = 0
    var body: some View {
        ZStack {
            if let rows = library.episodes[show.id] {
                EpisodeList(episodes: rows, source: .show(show.id), query: $episodeQuery, search: $search, openShow: nil, show: show, openDetails: openDetails)
            } else if let loadError {
                ContentUnavailableView { Label("Couldn’t Load Episodes", systemImage: "exclamationmark.circle") }
                    description: { Text(loadError) }
                    actions: { Button("Retry Loading Episodes") { retry += 1 } }
            }
            else { ProgressView("Loading episodes…") }
        }
        .navigationBarTitleDisplayMode(.inline)
        .floatingNavigationBar()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShowFollowButton(show: show)
                    .labelStyle(.iconOnly)
                EpisodeSearchActions(search: $search, filter: $episodeQuery.filter, canSearch: library.episodes[show.id] != nil)
                Menu {
                    ShareLink(item: StudioSite.home.appending(queryItems: [URLQueryItem(name: "start", value: "feed_\(show.id)")])) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .task(id: "\(ObjectIdentifier(library.session))-\(retry)") {
            loadError = nil
            do { try await library.load(show) }
            catch { if !Task.isCancelled { loadError = LibraryError.message(for: error) } }
        }
    }
}

struct Cover: View {
    let artwork: String?
    let radius: CGFloat
    var body: some View {
        Rectangle().fill(.quaternary).aspectRatio(1, contentMode: .fit)
            .overlay {
                CoverImage(url: artwork.flatMap(URL.init(string:))).id(artwork)
            }.clipShape(RoundedRectangle(cornerRadius: radius)).accessibilityHidden(true)
    }
}

private struct CoverImage: View {
    let url: URL?
    @State private var retriedCancellation = false

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                let cancelled = (phase.error as? URLError)?.code == .cancelled
                Image(systemName: "waveform").foregroundStyle(.secondary)
                    .task(id: cancelled) {
                        if cancelled && !Task.isCancelled { retriedCancellation = true }
                    }
            }
        }
        .id(retriedCancellation)
        .onDisappear { retriedCancellation = false }
    }
}
