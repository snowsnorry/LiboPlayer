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

struct LibrarySearchSlot: UIViewRepresentable {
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
    @State private var searchBarHeight: CGFloat = 0
    @State private var titleBottom: CGFloat?
    @State private var titlesMeet = false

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

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                PadLibraryFeed(episodes: hasEpisodes ? library.feed : [], query: $query,
                               openSection: openSection, openShow: openShow, openDetails: openDetails) {
                    feedStatus
                }
                .navigationTitle(Text(verbatim: ""))
                .navigationBarTitleDisplayMode(.inline)
                .floatingNavigationBar()
                .toolbar { ToolbarItem(placement: .topBarTrailing) { profileButton } }
            } else {
                phoneHome
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await library.refresh() }
    }

    private var phoneHome: some View {
        let compact = hasEpisodes && titlesMeet
        return List {
            ForEach(LibrarySection.allCases, id: \.self) { section in
                NavigationLink(value: LibraryRoute.section(section)) {
                    Label {
                        Text(section.title)
                    } icon: {
                        Image(systemName: section.icon).foregroundStyle(.tint)
                    }
                    .frame(minHeight: 44)
                }
            }

            Text("Latest Episodes")
                .font(.headline)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .onGeometryChange(for: Bool.self) { geometry in
                    guard let titleBottom else { return false }
                    return geometry.frame(in: .global).minY <= titleBottom
                } action: { titlesMeet = $0 }
                .opacity(compact ? 0 : 1)
                .accessibilityHidden(compact)
                .frame(minHeight: 44)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowSeparator(.hidden)

            Section {
                if hasEpisodes {
                    episodeResults
                } else {
                    feedStatus
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                }
            } header: {
                if hasEpisodes {
                    Color.clear
                        .frame(height: searchBarHeight)
                        .background { LibrarySearchSlot(edge: searchEdge) }
                        .anchorPreference(key: SearchBarBounds.self, value: .bounds) { $0 }
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        // Keep the editing control outside recycled list cells so filtering retains keyboard focus.
        .overlayPreferenceValue(SearchBarBounds.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    let bounds = geometry[anchor]
                    HStack(spacing: 4) {
                        EpisodeSearchBar(text: $query.title, edge: searchEdge, pinned: compact)
                        EpisodeFilterMenu(filter: $query.filter)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: bounds.width)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { searchBarHeight = $0 }
                    .offset(x: bounds.minX, y: bounds.minY)
                }
            }
        }
        .screenTitle(compact ? Text("Latest Episodes") : Text("Library")) { titleBottom = $0 }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { profileButton } }
    }

    @ViewBuilder private var episodeResults: some View {
        let results = query.results(in: library.feed, isFinished: player.isFinished)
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

private struct SearchBarBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct EpisodeSearchBar: UIViewRepresentable {
    @Binding var text: String
    var editingChanged: ((Bool) -> Void)?
    var edge: LibrarySearchEdge?
    var pinned = false
    @Environment(\.locale) private var locale

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.enablesReturnKeyAutomatically = false
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        edge?.attach(bar, pinned: pinned)
        context.coordinator.text = $text
        context.coordinator.editingChanged = editingChanged
        bar.placeholder = String(localized: "Search episode titles", locale: locale)
        if bar.text != text { bar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var text: Binding<String>
        var editingChanged: ((Bool) -> Void)?

        init(text: Binding<String>) { self.text = text }

        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) { editingChanged?(true) }
        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) { editingChanged?(false) }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text.wrappedValue = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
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
                EpisodeList(episodes: rows, source: saved ? .saved : .downloaded, query: $query, openShow: openShow, openDetails: openDetails)
            }
        }
        .task(id: library.ready) { if saved { await library.checkSavedAvailability() } }
        .searchable(text: $query.title, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search episode titles")
    }
}
