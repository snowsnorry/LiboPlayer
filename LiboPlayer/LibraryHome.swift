import SwiftUI
import UIKit

extension View {
    @ViewBuilder func floatingNavigationBar() -> some View {
        if #available(iOS 26, *) {
            toolbarBackground(.hidden, for: .navigationBar)
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    @ViewBuilder func screenTitle(_ title: Text, besideBackButtonOnPad: Bool = false, onBottomChange: ((CGFloat) -> Void)? = nil) -> some View {
        let screen = frame(maxWidth: .infinity)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)

        if besideBackButtonOnPad && UIDevice.current.userInterfaceIdiom == .pad {
            modifier(PadDestinationTitle(title: title))
        } else if #available(iOS 26, *) {
            screen.floatingNavigationBar().toolbar {
                ToolbarItem(placement: .principal) {
                    title.font(.headline)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .glassEffect(.regular, in: Capsule())
                        .accessibilityAddTraits(.isHeader)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                            onBottomChange?($0)
                        }
                }
                .sharedBackgroundVisibility(.hidden)
            }
        } else if let onBottomChange {
            screen.toolbar {
                ToolbarItem(placement: .principal) {
                    title.font(.headline).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                            onBottomChange($0)
                        }
                }
            }
        } else {
            screen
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
@MainActor
final class LibrarySearchEdge {
    weak var scrollView: UIScrollView? {
        didSet {
            if #available(iOS 26, *), oldValue !== scrollView {
                interaction?.scrollView = scrollView
            }
        }
    }

    private weak var installedEffect: (any UIInteraction)?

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

enum LibrarySection: String, CaseIterable, Codable {
    case following, saved, downloaded

    var title: LocalizedStringResource {
        switch self {
        case .following: "Following"
        case .saved: "Saved"
        case .downloaded: "Downloaded"
        }
    }

    var icon: String {
        switch self {
        case .following: "heart"
        case .saved: "bookmark"
        case .downloaded: "arrow.down.circle"
        }
    }
}

struct LibraryHome<ProfileButton: View>: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Binding var query: EpisodeQuery
    @State private var searchEdge = LibrarySearchEdge()
    @State private var searchBarHeight: CGFloat = 52
    @State private var search = CatalogSearchSession()
    @State private var linksHeight: CGFloat = 0
    @State private var titleBottom: CGFloat?
    @State private var titlesMeet = false
    @State private var padHeadingPinned = false

    let archiveError: String?
    let retryArchive: () -> Void
    let signIn: () -> Void
    let browseShows: () -> Void
    let profileButton: ProfileButton
    let openDetails: (Episode, EpisodeListContext) -> Void
    let openSection: (LibrarySection) -> Void
    let openShow: (Show) -> Void

    private var hasEpisodes: Bool {
        library.ready && library.account != nil && !library.subscriptions.isEmpty
            && archiveError == nil && library.archiveReady && !library.feed.isEmpty
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var controlsTrailingInset: CGFloat { isPad ? 10 : 16 }
    private var compact: Bool { hasEpisodes && titlesMeet }

    private var headerPinned: Bool { isPad ? padHeadingPinned : compact }

    var body: some View {
        let displayedQuery = query
        let results = displayedQuery.results(in: library.feed, isFinished: player.isFinished)
        ScrollViewReader { proxy in
            let list = feedList(results)
                .listStyle(.plain)
                .listSectionSpacing(0)
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await library.refresh() }
                // Keep a single editing control above the recycled section header.
                .overlayPreferenceValue(SearchBarBounds.self) { anchor in
                    if let anchor {
                        GeometryReader { geometry in
                            let bounds = geometry[anchor]
                            searchField
                                .frame(width: bounds.width)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { searchBarHeight = $0 }
                                .offset(x: bounds.minX, y: bounds.minY)
                        }
                    }
                }
                .onChange(of: displayedQuery, initial: true) { previous, current in
                    search.update(text: current.title, changed: previous != current)
                    if search.isPresented, previous.title != current.title, headerPinned, let first = results.first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
                .onChange(of: search.returnToTop && displayedQuery.title.isEmpty) { _, ready in
                    if ready {
                        proxy.scrollTo(LibrarySection.following, anchor: .top)
                        search.returnToTop = false
                    }
                }

            if isPad {
                let padList = list.navigationTitle(Text(verbatim: ""))
                    .navigationBarTitleDisplayMode(.inline)
                    .floatingNavigationBar()
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { profileButton } }
                if #available(iOS 18, *) {
                    padList.onScrollGeometryChange(for: Bool.self) { scroll in
                        linksHeight > 0 && scroll.contentOffset.y + scroll.contentInsets.top >= linksHeight
                    } action: { _, pinned in padHeadingPinned = pinned }
                } else {
                    padList
                }
            } else {
                list.backgroundPreferenceValue(InlineHeading.self) { location in
                    GeometryReader { geometry in
                        let pinned = location.hasPassed(titleBottom, in: geometry)
                        Color.clear.onChange(of: pinned, initial: true) { _, pinned in titlesMeet = pinned }
                    }
                }
                    .screenTitle(compact ? Text("Latest Episodes") : Text("Library")) { titleBottom = $0 }
                    .toolbar {
                        if compact {
                            ToolbarItemGroup(placement: .topBarTrailing) { searchActions }
                        } else {
                            ToolbarItem(placement: .topBarTrailing) { profileButton }
                        }
                    }
            }
        }
    }

    private func feedList(_ results: [Episode]) -> some View {
        List {
            introduction
            if !isPad {
                sectionHeading
                    .opacity(compact ? 0 : 1)
                    .allowsHitTesting(!compact)
                    .accessibilityHidden(compact)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: controlsTrailingInset))
                    .listRowSeparator(.hidden)
            }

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
                if isPad || (hasEpisodes && search.isPresented) {
                    VStack(spacing: 0) {
                        if isPad {
                            sectionHeading
                                .textCase(nil)
                                .padding(.leading, 24)
                                .padding(.trailing, controlsTrailingInset)
                        }
                        if hasEpisodes && search.isPresented {
                            Color.clear
                                .frame(height: searchBarHeight)
                                .background { LibrarySearchSlot(edge: searchEdge) }
                                .anchorPreference(key: SearchBarBounds.self, value: .bounds) { $0 }
                                .padding(.leading, 8)
                                .padding(.trailing, controlsTrailingInset)
                        }
                    }
                    .listRowInsets(EdgeInsets())
                }
            }
        }
    }

    private var searchField: some View {
        CatalogSearchField(text: $query.title, prompt: "Search episode titles", edge: searchEdge, pinned: headerPinned) {
            search.close(text: &query.title)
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
                        Text(section.title)
                    } icon: {
                        Image(systemName: section.icon).foregroundStyle(.tint)
                    }
                    .frame(minHeight: 44)
                }
                .preference(key: InlineHeading.self, value: .links)
            }
        }
    }

    private var sectionHeading: some View {
        HStack(spacing: 0) {
            Text("Latest Episodes")
                .font(isPad ? .title2.bold() : .headline)
                .foregroundStyle(isPad ? .primary : .secondary)
                .accessibilityAddTraits(.isHeader)
                .anchorPreference(key: InlineHeading.self, value: .bounds) { .heading($0) }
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
        EpisodeFilterMenu(filter: $query.filter)
    }

    @ViewBuilder private var feedStatus: some View {
        if !library.ready {
            if library.busy { ProgressView("Loading shows…") }
            else { Button("Load Shows") { Task { await library.refresh() } } }
        } else if library.account == nil {
            VStack(spacing: 12) {
                Text("Sign in to see episodes from the shows you follow.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Sign in with Telegram", action: signIn).buttonStyle(.bordered)
            }
            .padding(.vertical)
        } else if library.subscriptions.isEmpty {
            ContentUnavailableView { Label("No Followed Shows", systemImage: "heart") }
                actions: { Button("Browse Shows", action: browseShows) }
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

// A fast scroll can recycle the inline heading before it reports crossing the toolbar.
private enum InlineHeading: PreferenceKey {
    case links, heading(Anchor<CGRect>), episodes

    static var defaultValue: Self { .episodes }

    static func reduce(value: inout Self, nextValue: () -> Self) {
        switch nextValue() {
        case .heading(let anchor): value = .heading(anchor)
        case .links:
            if case .episodes = value { value = .links }
        case .episodes: break
        }
    }

    func hasPassed(_ titleBottom: CGFloat?, in geometry: GeometryProxy) -> Bool {
        guard let titleBottom else { return false }
        switch self {
        case .links: return false
        case .episodes: return true
        case .heading(let anchor):
            return geometry[anchor].minY + geometry.frame(in: .global).minY <= titleBottom
        }
    }
}

private struct SearchBarBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ShowGrid: View {
    let shows: [Show]
    let signIn: () -> Void
    let openShow: (Show) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(shows) { show in
                Button { openShow(show) } label: {
                    tile(for: show)
                        .padding(8)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16))
                .contextMenu {
                    ControlGroup {
                        ShowFollowButton(show: show, signIn: signIn)
                        ShareLink(item: StudioSite.home.appending(queryItems: [URLQueryItem(name: "start", value: "feed_\(show.id)")])) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                    Divider()
                    Button("Go to Show", systemImage: "dot.radiowaves.left.and.right") { openShow(show) }
                } preview: {
                    tile(for: show)
                        .padding(16)
                        .frame(idealWidth: 360)
                }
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

    private func tile(for show: Show) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Cover(artwork: show.artwork, radius: 12)
            Text(show.name).font(.subheadline.weight(.semibold)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShowFollowButton: View {
    @Environment(PodcastLibrary.self) private var library
    let show: Show
    let signIn: () -> Void

    var body: some View {
        let followed = library.subscriptions[show.id] != nil
        let title: LocalizedStringKey = followed ? "Unfollow Show" : "Follow Show"
        Button(title, systemImage: followed ? "heart.fill" : "heart") {
            if library.account == nil { signIn() }
            else { Task { await library.toggle(show) } }
        }
        .disabled(!library.changing.isEmpty || library.busy)
    }
}

struct CollectionEpisodes: View {
    @Environment(PodcastLibrary.self) private var library
    @State private var search = CatalogSearchSession()
    @Binding var query: EpisodeQuery
    let section: LibrarySection
    let openDetails: (Episode, EpisodeListContext) -> Void
    let openShow: (Show) -> Void

    var body: some View {
        let saved = section == .saved
        let rows = saved ? library.savedEpisodes : library.collection.downloaded
        Group {
            if rows.isEmpty {
                if saved { ContentUnavailableView("No Saved Episodes", systemImage: "bookmark") }
                else { ContentUnavailableView("No Downloaded Episodes", systemImage: "arrow.down.circle") }
            } else {
                EpisodeList(episodes: rows, source: saved ? .saved : .downloaded, query: $query, search: $search, openShow: openShow, openDetails: openDetails)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            EpisodeSearchActions(search: $search, filter: $query.filter)
                        }
                    }
            }
        }
        .task(id: library.ready) { if saved { await library.checkSavedAvailability() } }
    }
}
