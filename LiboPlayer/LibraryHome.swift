import SwiftUI
import UIKit

extension EnvironmentValues {
    var accentFillLabelColor: Color {
        colorScheme == .dark && colorSchemeContrast == .increased ? .black : .white
    }
}

extension View {
    @ViewBuilder func floatingNavigationBar() -> some View {
        if #available(iOS 26, *) {
            toolbarBackground(.hidden, for: .navigationBar)
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    @ViewBuilder func screenTitle(_ title: Text, besideBackButtonOnPad: Bool = false) -> some View {
        if besideBackButtonOnPad && UIDevice.current.userInterfaceIdiom == .pad {
            modifier(PadDestinationTitle(title: title))
        } else {
            frame(maxWidth: .infinity)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder func listScreenTitle(_ title: Text) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            let content = frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(Text(verbatim: ""))
                .navigationBarTitleDisplayMode(.inline)
            let heading = title.font(.headline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityAddTraits(.isHeader)
            if #available(iOS 26, *) {
                content.safeAreaBar(edge: .top, spacing: 0) { heading }
                    .floatingNavigationBar()
            } else {
                content.safeAreaInset(edge: .top, spacing: 0) {
                    heading.background(.bar)
                }
            }
        } else {
            screenTitle(title)
        }
    }
}

private struct PadDestinationTitle: ViewModifier {
    let title: Text
    @State private var width: CGFloat = 0

    private let horizontalPadding: CGFloat = 16

    // A leading toolbar item initially proposes an icon-sized width. Give text
    // its intrinsic width, capped to leave room for Back and the centered tabs.
    private var heading: some View {
        title.font(.headline)
            .lineLimit(1)
            .frame(maxWidth: max(44, width / 2 - 200 - 2 * horizontalPadding), alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityAddTraits(.isHeader)
    }

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle(Text(verbatim: ""))
            .navigationBarTitleDisplayMode(.inline)
            .floatingNavigationBar()
            .toolbar {
                if #available(iOS 26, *) {
                    ToolbarItem(placement: .topBarLeading) {
                        heading.padding(.horizontal, horizontalPadding)
                            .frame(minHeight: 44)
                            .glassEffect(.regular, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarLeading) { heading }
                }
            }
    }
}

// The search field lives in an overlay to retain keyboard focus. Connect it to
// the list's own edge effect when pinned so UIKit draws a single soft edge.
@MainActor @Observable
final class LibrarySearchEdge {
    private(set) var height: CGFloat = 0
    var pinned = false

    @ObservationIgnored weak var scrollView: UIScrollView? {
        didSet {
            if #available(iOS 26, *), oldValue !== scrollView {
                interaction?.scrollView = scrollView
            }
        }
    }

    @ObservationIgnored private weak var installedEffect: (any UIInteraction)?
    @ObservationIgnored private var resizeAnchor: (offset: CGFloat, targetHeight: CGFloat)?

    func resize(to height: CGFloat, preserveOffset: Bool) {
        guard height != self.height else { return }
        self.height = height
        resizeAnchor = nil
        guard preserveOffset, let scrollView, scrollView.contentOffset.y > -scrollView.adjustedContentInset.top else { return }
        resizeAnchor = (scrollView.contentOffset.y, height)
    }

    func releaseScrollOffset() { resizeAnchor = nil }

    func didLayoutSlot(_ slot: UIView) {
        guard resizeAnchor != nil else { return }
        // List adjusts its scroll offset after laying out a self-sizing pinned header.
        DispatchQueue.main.async { [weak self, weak slot] in
            guard let self, let anchor = resizeAnchor, let scrollView, let slot, slot.window != nil else { return }
            if scrollView.isTracking || scrollView.isDecelerating {
                releaseScrollOffset()
                return
            }
            let bottom = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            let y = max(-scrollView.adjustedContentInset.top, min(anchor.offset, bottom))
            if scrollView.contentOffset.y != y { scrollView.contentOffset.y = y }
            if abs(slot.bounds.height - anchor.targetHeight) < 0.5 / slot.traitCollection.displayScale {
                releaseScrollOffset()
            }
        }
    }

    @available(iOS 26, *)
    private var interaction: UIScrollEdgeElementContainerInteraction? {
        installedEffect as? UIScrollEdgeElementContainerInteraction
    }

    func attach(_ bar: UISearchBar, pinned: Bool) {
        guard #available(iOS 26, *) else { return }
        if let interaction, interaction.view !== bar {
            interaction.view?.removeInteraction(interaction)
            installedEffect = nil
        }
        if pinned, interaction == nil {
            let effect = UIScrollEdgeElementContainerInteraction()
            effect.edge = .top
            effect.scrollView = scrollView
            bar.addInteraction(effect)
            installedEffect = effect
        } else if !pinned, let interaction {
            bar.removeInteraction(interaction)
            installedEffect = nil
        }
    }
}

private struct LibrarySearchSlot: UIViewRepresentable {
    let edge: LibrarySearchEdge

    final class Marker: UIView {
        weak var edge: LibrarySearchEdge?

        override func layoutSubviews() {
            super.layoutSubviews()
            edge?.didLayoutSlot(self)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    edge?.scrollView = scrollView
                    return
                }
                ancestor = view.superview
            }
        }
    }

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.edge = edge
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {}
}

enum LibrarySection: String, CaseIterable {
    case following, saved, downloaded, history

    var title: LocalizedStringResource {
        switch self {
        case .following: "Favorite Shows"
        case .saved: "Saved Episodes"
        case .downloaded: "Downloaded Episodes"
        case .history: "Listening History"
        }
    }

    var icon: String {
        switch self {
        case .following: "heart"
        case .saved: "bookmark"
        case .downloaded: "arrow.down.circle"
        case .history: "clock.arrow.circlepath"
        }
    }
}

struct EmptyFavoritesView: View {
    @Environment(\.accentFillLabelColor) private var accentFillLabelColor
    let browseShows: () -> Void
    var inFeed = false

    var body: some View {
        ContentUnavailableView {
            Label {
                if inFeed {
                    Text("Add a show to your favorites to see its new episodes here.")
                        .font(.body)
                        .frame(maxWidth: 360)
                } else {
                    Text("No Favorite Shows")
                }
            } icon: {
                Image(systemName: "heart").foregroundStyle(.secondary)
            }
        } actions: {
            Button(action: browseShows) {
                Text("Browse Shows").foregroundStyle(accentFillLabelColor)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
        }
    }
}

struct LibrarySectionLabel: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(\.displayScale) private var displayScale
    let section: LibrarySection

    private var count: Int {
        switch section {
        case .following: library.followedShowCount
        case .saved: library.savedEpisodeCount
        case .downloaded: library.collection.downloadedCount
        case .history: 0
        }
    }

    var body: some View {
        let count = self.count
        HStack(spacing: 5) {
            Text(section.title)
            if count > 0 {
                CountBadge(count: count)
                    .offset(y: 2 / displayScale)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LibrarySearchSpace: View, Animatable {
    var height: CGFloat
    let edge: LibrarySearchEdge

    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    var body: some View {
        // Give List each intermediate height so it lays out the episode rows on every frame.
        Color.clear
            .frame(height: height)
            .background { LibrarySearchSlot(edge: edge) }
            .animation(nil, value: height)
    }
}

private struct LibraryFeedHeader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hasEpisodes: Bool
    let search: CatalogSearchSession
    let searchEdge: LibrarySearchEdge
    @Binding var hidesPlayed: Bool

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var controlsTrailingInset: CGFloat { isPad ? 10 : 16 }

    var body: some View {
        VStack(spacing: 0) {
            sectionHeading
                .textCase(nil)
                .padding(.leading, isPad ? 24 : 16)
                .padding(.trailing, controlsTrailingInset)
            if hasEpisodes {
                LibrarySearchSpace(height: searchEdge.height, edge: searchEdge)
                    .animation(reduceMotion ? nil : CatalogSearchPresentation.animation, value: searchEdge.height)
                    .anchorPreference(key: SearchBarBounds.self, value: .bounds) { $0 }
                    .padding(.leading, 8)
                    .padding(.trailing, controlsTrailingInset)
            }
        }
        .listRowInsets(EdgeInsets())
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.frame(in: .named("LibraryFeed")).minY <= 1
        } action: { pinned in
            if !isPad { searchEdge.pinned = pinned }
        }
    }

    private var sectionHeading: some View {
        HStack(spacing: 0) {
            Text("Latest Episodes")
                .font(isPad ? .title2.bold() : .headline)
                .foregroundStyle(Color(uiColor: .label))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if hasEpisodes { searchActions }
        }
        .frame(minHeight: 44)
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var searchActions: some View {
        if !search.isPresented {
            CatalogSearchButton(prompt: "Search episode titles") { search.open() }
        }
        EpisodeFilterMenu(hidesPlayed: $hidesPlayed, inListHeader: true)
    }
}

struct LibraryHome: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    let header: TabHeader
    @Binding var query: EpisodeQuery
    @State private var searchEdge = LibrarySearchEdge()
    @State private var search = CatalogSearchSession()
    @State private var linksHeight: CGFloat = 0

    let archiveError: String?
    let retryArchive: () -> Void
    let browseShows: () -> Void
    let openDetails: (Episode, EpisodeListContext) -> Void
    let openSection: (LibrarySection) -> Void
    let openShow: (Show) -> Void

    private var hasEpisodes: Bool {
        library.ready && !library.subscriptions.isEmpty
            && archiveError == nil && library.archiveReady && !library.feed.isEmpty
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        let displayedQuery = query
        let results = displayedQuery.results(in: library.feed, isFinished: player.isFinished)
        ScrollViewReader { proxy in
            let list = feedList(results)
                .modifier(EpisodeListAnimation(ids: results.map(\.id)))
                .listStyle(.plain)
                .listSectionSpacing(0)
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await library.refresh() }
                .anchoredSearchField(search: search, onHeightChange: { height in
                    if search.isPresented { searchEdge.resize(to: height, preserveOffset: !search.returnToTop) }
                }) { searchField }
                .onChange(of: displayedQuery, initial: true) { previous, current in
                    if previous != current { searchEdge.releaseScrollOffset() }
                    search.update(text: current.title, changed: previous != current)
                    if search.isPresented, previous.title != current.title, searchEdge.pinned, let first = results.first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
                .onChange(of: search.returnToTop && displayedQuery.title.isEmpty) { _, ready in
                    if ready {
                        if isPad { proxy.scrollTo(LibrarySection.following, anchor: .top) }
                        else { proxy.scrollTo(CatalogScrollAnchor.top, anchor: .top) }
                        search.returnToTop = false
                    }
                }

            if isPad, #available(iOS 18, *) {
                list.onScrollGeometryChange(for: Bool.self) { scroll in
                    linksHeight > 0 && scroll.contentOffset.y + scroll.contentInsets.top >= linksHeight
                } action: { _, pinned in searchEdge.pinned = pinned }
            } else {
                list
            }
        }
    }

    private func feedList(_ results: [Episode]) -> some View {
        List {
            if !isPad { header.id(CatalogScrollAnchor.top) }
            introduction

            Section {
                if hasEpisodes {
                    if results.isEmpty {
                        ContentUnavailableView("No Matching Episodes", systemImage: "magnifyingglass",
                                               description: Text("Try another title or listening status."))
                            .listRowSeparator(.hidden)
                    }
                    ForEach(results) { episode in
                        EpisodeListRow(episode: episode, source: .latestEpisodes, rows: results, openShow: openShow) {
                            openDetails(episode, .catalog(query))
                        }
                    }
                } else {
                    feedStatus.frame(maxWidth: .infinity).listRowSeparator(.hidden)
                }
            } header: {
                if #available(iOS 26, *) {
                    // The heading and search slot supply their own horizontal padding.
                    feedHeader.listRowInsets([.top, .horizontal], 0)
                } else {
                    feedHeader.listRowInsets(EdgeInsets())
                }
            }
        }
        .coordinateSpace(name: "LibraryFeed")
    }

    private var feedHeader: some View {
        LibraryFeedHeader(hasEpisodes: hasEpisodes, search: search, searchEdge: searchEdge,
                          hidesPlayed: $query.hidesPlayed)
    }

    private var searchField: some View {
        CatalogSearchField(text: $query.title, prompt: "Search episode titles", edge: searchEdge) {
            search.close(text: &query.title)
            searchEdge.resize(to: 0, preserveOffset: !search.returnToTop)
        }
    }

    @ViewBuilder private var introduction: some View {
        if isPad {
            PadLibraryLinks(openSection: openSection)
                .padding(.top, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { linksHeight = $0 }
                .id(LibrarySection.following)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
        } else {
            ForEach(LibrarySection.allCases, id: \.self) { section in
                NavigationLink(value: LibraryRoute.section(section)) {
                    Label {
                        LibrarySectionLabel(section: section)
                    } icon: {
                        Image(systemName: section.icon).foregroundStyle(.tint)
                    }
                    .frame(minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder private var feedStatus: some View {
        if !library.ready {
            if library.busy { ProgressView("Loading shows…") }
            else { Button("Load Shows") { Task { await library.refresh() } } }
        } else if library.subscriptions.isEmpty {
            EmptyFavoritesView(browseShows: browseShows, inFeed: true)
        } else if let archiveError {
            ContentUnavailableView { Label("Couldn’t Load Episodes", systemImage: "exclamationmark.circle") }
                description: { Text(archiveError) }
                actions: { Button("Try Again", action: retryArchive) }
        } else if !library.archiveReady {
            ProgressView("Loading episodes…")
        } else {
            ContentUnavailableView("No Episodes in Your Followed Shows", systemImage: "rectangle.stack")
        }
    }
}

struct ShowGrid: View {
    let shows: [Show]
    let openShow: (Show) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(shows) { show in
                Button { openShow(show) } label: {
                    ShowTile(show: show)
                        .padding(8)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                .showContextMenu(for: show, openShow: openShow)
            }
        }
        .padding(.horizontal, 10)
    }

    private var columns: [GridItem] {
        let column = GridItem(.flexible(), spacing: 0, alignment: .top)
        if typeSize.isAccessibilitySize { return [column] }
        if UIDevice.current.userInterfaceIdiom == .pad {
            return [GridItem(.adaptive(minimum: 155), spacing: 0, alignment: .top)]
        }
        return [column, column]
    }
}

private struct ShowTile: View {
    let show: Show

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Cover(artwork: show.artwork, radius: 12)
            Text(show.name).font(.subheadline.weight(.semibold)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func showContextMenu(for show: Show, openShow: @escaping (Show) -> Void) -> some View {
        contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16))
            .contextMenu {
                ControlGroup {
                    ShowFollowButton(show: show)
                    ShareLink(item: StudioSite.home.appending(queryItems: [URLQueryItem(name: "start", value: "feed_\(show.id)")])) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
                Divider()
                Button("Go to Show", systemImage: "dot.radiowaves.left.and.right") { openShow(show) }
            } preview: {
                ShowTile(show: show)
                    .padding(16)
                    .frame(idealWidth: 360)
            }
    }
}

struct ShowFollowButton: View {
    @Environment(PodcastLibrary.self) private var library
    let show: Show

    var body: some View {
        let followed = library.subscriptions[show.id] != nil
        let title: LocalizedStringKey = followed ? "Unfollow Show" : "Follow Show"
        Button(title, systemImage: followed ? "heart.fill" : "heart") {
            Task { await library.toggle(show) }
        }
        .disabled(!library.changing.isEmpty || library.busy)
    }
}

struct CollectionEpisodes: View {
    @Environment(PodcastLibrary.self) private var library
    @State private var search = CatalogSearchSession()
    @State private var confirmingRemoval = false
    @Binding var query: EpisodeQuery
    let section: LibrarySection
    let openDetails: (Episode, EpisodeListContext) -> Void
    let openShow: (Show) -> Void

    private var saved: Bool { section == .saved }

    var body: some View {
        let rows = saved ? library.savedEpisodes : library.collection.downloaded
        EpisodeList(episodes: rows, source: saved ? .saved : .downloaded, query: $query, search: search, openShow: openShow, openDetails: openDetails)
            .overlay {
                if rows.isEmpty {
                    if saved {
                        ContentUnavailableView("No Saved Episodes", systemImage: "bookmark",
                                               description: Text("Save episodes you want to listen to later and they’ll appear here."))
                    } else {
                        ContentUnavailableView("No Downloaded Episodes", systemImage: "icloud.and.arrow.down",
                                               description: Text("Download episodes to listen offline and they’ll appear here."))
                    }
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !rows.isEmpty && !search.isPresented {
                        CatalogSearchButton(prompt: "Search episode titles") { search.open() }
                    }
                    Menu {
                        HidePlayedButton(hidesPlayed: $query.hidesPlayed)
                        Divider()
                        Button(role: .destructive) {
                            confirmingRemoval = true
                        } label: {
                            if saved { Label("Remove All from Saved", systemImage: "bookmark.slash") }
                            else { Label("Delete All Downloads", systemImage: "trash") }
                        }
                        .tint(rows.isEmpty ? .gray : .red)
                        .disabled(rows.isEmpty)
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
            .alert(saved ? Text("Remove all episodes from Saved?") : Text("Delete all downloads?"),
                   isPresented: $confirmingRemoval) {
                Button("Cancel", role: .cancel) {}
                Button(role: .destructive, action: removeAll) {
                    if saved { Text("Remove All") } else { Text("Delete All") }
                }
            } message: {
                if saved {
                    Text("Saved episodes will be removed from your library on all synced devices. Downloads will be kept.")
                } else {
                    Text("Downloaded episodes will be removed from this device. You can download them again if they’re available.")
                }
            }
            .onChange(of: rows.isEmpty) { _, empty in
                if empty {
                    confirmingRemoval = false
                    search.close(text: &query.title)
                }
            }
            .task(id: library.ready) { if saved { await library.checkSavedAvailability() } }
    }

    private func removeAll() {
        if saved {
            library.removeAllSavedEpisodes()
        } else {
            do { try library.collection.removeAllDownloads() }
            catch { library.message = LibraryError.message(for: error) }
        }
    }
}
