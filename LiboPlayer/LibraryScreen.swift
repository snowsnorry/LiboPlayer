import SwiftUI

private enum LibraryTab: CaseIterable, Hashable {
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
    case category(StudioCategory)
    case section(LibrarySection)
    case show(Show)
    case episode(Episode, QueueSource, context: EpisodeListContext? = nil)
}

enum EpisodeAccountRequest {
    case playback(Episode)
    case comments(onSignIn: () -> Void)

    var playbackEpisode: Episode? {
        if case .playback(let episode) = self { return episode }
        return nil
    }
}

private extension View {
    @ViewBuilder func accountDialog<Dialog: View>(isPresented: Binding<Bool>, onDismiss: @escaping () -> Void,
                                                   @ViewBuilder content: @escaping () -> Dialog) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        } else {
            sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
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
    @State private var padPlayerHeight: CGFloat = 0
    @State private var path = [LibraryRoute]()
    @State private var libraryPath = [LibraryRoute]()
    @State private var searchPath = [LibraryRoute]()
    @State private var completedLoginSession: String?
    @State private var guestOfferSession: String?
    @State private var showingAccount = false
    @State private var showingLogin = false
    @State private var episodeRequest: EpisodeAccountRequest?
    @State private var archiveError: String?
    @State private var archiveRetry = 0
    @State private var showSearch = ""
    @State private var searchTabShowQuery = ""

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
            .onChange(of: library.storageOwner) {
                // Only an in-place login may carry the visible episode across accounts.
                let keepEpisode = episodeRequest != nil && library.isSignedIn
                    && (showingLogin || completedLoginSession == library.currentCredential?.sessionID)
                if !keepEpisode {
                    tab = .home
                    showingAccount = false
                }
                for item in LibraryTab.allCases where !keepEpisode || item != tab {
                    navigationPath(for: item).wrappedValue = []
                }
                showSearch = ""
                searchTabShowQuery = ""
                player.useAccount()
            }
            .onChange(of: phase) { _, phase in
                if phase == .active { player.checkSleepTimer() }
                else { player.save(publish: player.playing) }
            }
            .sheet(isPresented: Binding(get: { player.expanded }, set: { player.expanded = $0 })) {
                PlayerSheet(navigate: navigateFromPlayer)
                    .presentationDragIndicator(.visible)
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
            .accountDialog(isPresented: $showingAccount, onDismiss: {
                if case .comments(let onSignIn) = episodeRequest, let completedLoginSession,
                   completedLoginSession == library.currentCredential?.sessionID {
                    onSignIn()
                }
                episodeRequest = nil
                guestOfferSession = completedLoginSession
                completedLoginSession = nil
                if !library.ready { Task { await library.refresh() } }
            }) {
                if showingLogin {
                    SignInPage(didSignIn: finishLogin)
                } else {
                    AccountProfileScreen { showingLogin = true }
                }
            }
            .onChange(of: episodeRequest?.playbackEpisode.map { library.hasAccess(to: $0) }) { _, unlocked in
                if unlocked == true { showingAccount = false }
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
            return library.hasGuestData && !showingAccount && !player.expanded
                && library.message == nil && player.message == nil
        }, set: { presented in
            if !presented { guestOfferSession = nil }
        })
    }

    @ViewBuilder private var tabsWithPlayer: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            if #available(iOS 18.0, *) {
                withPadPlayer(modernTabs)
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
                Group {
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        withPadPlayer(screen(for: item))
                    } else {
                        screen(for: item).safeAreaInset(edge: .bottom, spacing: 0) {
                            if player.hasPlayer {
                                MiniPlayer(inline: false)
                                    .padding(.vertical, 4)
                                    .background(.regularMaterial)
                            }
                        }
                    }
                }
                .tabItem { Label { Text(item.title) } icon: { Image(systemName: item.icon) } }
                .tag(item)
            }
        }
    }

    // Keep the player above navigation transitions. Apply its inset inside each
    // destination because the tab and navigation containers can drop an outer inset.
    private func withPadPlayer(_ content: some View) -> some View {
        content.overlay(alignment: .bottom) {
            VStack(spacing: 0) { padPlayer }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { padPlayerHeight = $0 }
        }
    }

    @ViewBuilder private var padPlayer: some View {
        if let episode = player.current {
            PadMiniPlayer(episode: episode, navigate: navigateFromPlayer)
        } else if player.hasPlayer {
            MiniPlayer(inline: false).padding(.horizontal)
        }
    }

    private func navigateFromPlayer(_ route: LibraryRoute) {
        player.expanded = false
        let path = navigationPath(for: tab)
        switch (path.wrappedValue.last, route) {
        case let (.episode(current, _, _), .episode(target, _, _)) where current.id == target.id:
            return
        case let (.show(current), .show(target)) where current.id == target.id:
            return
        default:
            path.wrappedValue.append(route)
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

    private func openAccount(for request: EpisodeAccountRequest? = nil) {
        episodeRequest = request
        showingLogin = !library.isSignedIn || (request != nil && library.needsReauthentication)
        showingAccount = true
    }

    private func finishLogin(_ session: String) {
        completedLoginSession = session
        // The verified profile arrives before the refreshed catalog. Avoid flashing
        // the profile for a subscriber while the episode's access is updating.
        switch (episodeRequest?.playbackEpisode?.access, library.profile?.membership) {
        case (nil, _), (.subscription, .active), (.subscription, .permanent):
            showingAccount = false
        default:
            showingLogin = false
        }
    }

    private func screen(for item: LibraryTab) -> some View {
        let header = TabHeader(title: item.title, isSignedIn: library.isSignedIn) {
            openAccount()
        }
        return NavigationStack(path: navigationPath(for: item)) {
            tabRoot(for: item, header: header)
                .safeAreaPadding(.bottom, padPlayerHeight)
                .modifier(TabRootHeader(header: header))
                .navigationDestination(for: LibraryRoute.self) { route in
                    destination(for: route, in: item)
                        .safeAreaPadding(.bottom, padPlayerHeight)
                }
        }
    }

    @ViewBuilder private func destination(for route: LibraryRoute, in item: LibraryTab) -> some View {
        switch route {
        case .homeSection(.allShows):
            AllShowsScreen(query: item == .search ? $searchTabShowQuery : $showSearch) {
                navigationPath(for: item).wrappedValue.append(.show($0))
            }
        case .category(let category):
            CategoryShowsScreen(category: category) { navigationPath(for: item).wrappedValue.append(.show($0)) }
        case .homeSection(let section):
            HomePage(section: section, navigate: { path.append($0) })
        case .show(let show):
            EpisodeQueryScope(key: "show." + show.id) { query in
                ShowScreen(episodeQuery: query, show: show) { episode, context in
                    navigationPath(for: item).wrappedValue.append(.episode(episode, .show(show.id), context: context))
                }
            }
        case .episode(let episode, let source, let context):
            EpisodeDetails(episode: episode, source: source, context: context, openAccount: openAccount) { show in
                navigationPath(for: item).wrappedValue.append(.show(show))
            }
        case .section(let section):
            Group {
                switch section {
                case .following: followedShowsGrid
                case .history:
                    EpisodeQueryScope(key: "section.history") { query in
                        HistoryScreen(query: query,
                                      openDetails: { libraryPath.append(.episode($0, .history)) },
                                      openShow: { libraryPath.append(.show($0)) })
                    }
                    .id(library.storageOwner)
                case .saved, .downloaded:
                    EpisodeQueryScope(key: "section." + section.rawValue) { query in
                        CollectionEpisodes(query: query, section: section, openDetails: {
                            libraryPath.append(.episode($0, section == .saved ? .saved : .downloaded, context: $1))
                        }, openShow: { libraryPath.append(.show($0)) })
                    }
                }
            }.listScreenTitle(section == .history && UIDevice.current.userInterfaceIdiom == .phone
                              ? Text("History") : Text(section.title))
        }
    }

    @ViewBuilder private func tabRoot(for item: LibraryTab, header: TabHeader) -> some View {
        switch item {
        case .home:
            if library.ready {
                HomePage(section: nil, tabHeader: header, navigate: { path.append($0) })
            } else { rootLoading(header) }
        case .library:
            EpisodeQueryScope(key: "library") { query in
                LibraryHome(header: header, query: query, archiveError: archiveError, retryArchive: { archiveRetry += 1 },
                            browseShows: browseShows,
                            openDetails: { libraryPath.append(.episode($0, .latestEpisodes, context: $1)) },
                            openSection: { libraryPath.append(.section($0)) }, openShow: { libraryPath.append(.show($0)) })
            }
            .id(library.storageOwner)
        case .search:
            EpisodeSearchScreen(header: header, archiveError: archiveError, retryArchive: { archiveRetry += 1 },
                                navigate: { searchPath.append($0) })
                .id(library.storageOwner)
        }
    }

    @ViewBuilder private func rootLoading(_ header: TabHeader) -> some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            VStack(spacing: 0) {
                header
                catalogLoading.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else { catalogLoading }
    }

    @ViewBuilder private var catalogLoading: some View {
        if library.busy { ProgressView("Loading shows…") }
        else { Button("Load Shows") { Task { await library.refresh() } } }
    }

    @ViewBuilder private var followedShowsGrid: some View {
        if !library.ready && library.followedShows.isEmpty { catalogLoading }
        else if library.followedShows.isEmpty {
            EmptyFavoritesView(browseShows: browseShows)
        } else {
            ScrollView {
                ShowGrid(shows: library.followedShows.sorted(by: Show.alphabetical)) { libraryPath.append(.show($0)) }
            }.refreshable { await library.refresh() }
        }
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
        .modifier(CatalogSearchPanel(text: $query, query: query, prompt: "Search show titles", search: search))
        .toolbar {
            if !search.isPresented {
                ToolbarItem(placement: .topBarTrailing) {
                    CatalogSearchButton(prompt: "Search show titles") { search.open() }
                }
            }
        }
        .listScreenTitle(Text("All Shows"))
    }
}

private struct EpisodeQueryScope<Content: View>: View {
    @State private var season: EpisodeQuery.Season?
    @State private var title = ""
    @AppStorage private var hidesPlayed: Bool
    private let content: (Binding<EpisodeQuery>) -> Content

    init(key: String, @ViewBuilder content: @escaping (Binding<EpisodeQuery>) -> Content) {
        _hidesPlayed = AppStorage(wrappedValue: false, "episodes.hidePlayed." + key)
        self.content = content
    }

    var body: some View {
        content(Binding(get: {
            EpisodeQuery(season: season, title: title, hidesPlayed: hidesPlayed)
        }, set: { query in
            season = query.season
            title = query.title
            if hidesPlayed != query.hidesPlayed { hidesPlayed = query.hidesPlayed }
        }))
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
                EpisodeList(episodes: rows, source: .show(show.id), query: $episodeQuery, search: search, openShow: nil, show: show, openDetails: openDetails)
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
                if library.episodes[show.id] != nil && !search.isPresented {
                    CatalogSearchButton(prompt: "Search episode titles") { search.open() }
                }
                Menu {
                    HidePlayedButton(hidesPlayed: $episodeQuery.hidesPlayed)
                    Divider()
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
    var onLoad: ((Image) -> Void)? = nil
    var body: some View {
        Rectangle().fill(.quaternary).aspectRatio(1, contentMode: .fit)
            .overlay {
                CoverImage(url: artwork.flatMap(URL.init(string:)), onLoad: onLoad).id(artwork)
            }.clipShape(RoundedRectangle(cornerRadius: radius)).accessibilityHidden(true)
    }
}

private struct CoverImage: View {
    let url: URL?
    let onLoad: ((Image) -> Void)?
    @State private var retriedCancellation = false

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
                    .onAppear { onLoad?(image) }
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
