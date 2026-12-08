import SwiftUI

struct EpisodeSearchScreen: View {
    @Environment(PodcastLibrary.self) private var library
    let header: TabHeader
    @Binding var query: String
    let openShow: (Show) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchBarHeight: CGFloat = 52
    @State private var titleHeight: CGFloat = 0
    @State private var isSearchActive = false
    @State private var retry = 0
    @State private var response: (request: Request, result: Result<[Episode], Error>)?

    private struct Request: Equatable {
        let term: String
        let session: ObjectIdentifier
        let retry: Int
    }

    let openDetails: (Episode, EpisodeListContext) -> Void

    var body: some View {
        let session = library.session
        let request = Request(term: query.trimmingCharacters(in: .whitespacesAndNewlines),
                              session: ObjectIdentifier(session), retry: retry)
        resultsList(request)
            .task(id: request) {
                response = nil
                guard request.term.count >= 3 else { return }
                do {
                    try await Task.sleep(for: .milliseconds(300))
                    let source = try await library.sessionForRequest()
                    try Task.checkCancellation()
                    let episodes = try await source.searchEpisodes(request.term)
                    try Task.checkCancellation()
                    response = (request, .success(episodes))
                } catch {
                    if !Task.isCancelled { response = (request, .failure(error)) }
                }
            }
    }

    @ViewBuilder private func resultsList(_ request: Request) -> some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            VStack(spacing: 0) {
                if isSearchActive { Color.clear.frame(height: searchBarHeight) }
                List {
                    if !isSearchActive {
                        header.row.hidden()
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                    }
                    Section {
                        results(request)
                    } header: {
                        if !isSearchActive { searchFieldSlot.listRowInsets(EdgeInsets()) }
                    }
                }
                .listStyle(.plain)
                .overlay { status(request) }
                .scrollDismissesKeyboard(.never)
            }
            .overlayPreferenceValue(SearchBarBounds.self) { anchor in
                GeometryReader { viewport in
                    let slot = anchor.map { viewport[$0] }
                    searchHeader(slot: slot, width: viewport.size.width)
                }
            }
        } else {
            List { results(request) }
            .listStyle(.plain)
            .overlay { status(request) }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search all shows’ episodes")
        }
    }

    private func searchHeader(slot: CGRect?, width: CGFloat) -> some View {
        let expanded = !isSearchActive && slot != nil
        let space = expanded ? max(0, slot?.minY ?? 0) : 0
        let travel: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.22)
        let fade: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.12)

        // Fade at the resting position. Only scrolling the idle list moves the title.
        return VStack(spacing: 0) {
            header.row
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
                .animation(expanded ? fade?.delay(0.22) : fade) { row in
                    row.opacity(expanded ? 1 : 0)
                }
                .frame(height: min(titleHeight, space), alignment: .bottom)
                .frame(height: space, alignment: .top)
                .allowsHitTesting(expanded && space > 0)
                .accessibilityHidden(!expanded || space <= 0)

            CatalogSearchField(text: $query, prompt: "Search all shows’ episodes", isActive: $isSearchActive) {
                isSearchActive = false
                query = ""
            }
            .padding(.horizontal, 8)
            .frame(width: expanded ? slot?.width : width)
            .geometryGroup()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { searchBarHeight = $0 }
        }
        .frame(maxWidth: .infinity)
        .animation(expanded ? travel : travel?.delay(0.12), value: expanded)
    }

    private var searchFieldSlot: some View {
        Color.clear.frame(height: searchBarHeight)
            .anchorPreference(key: SearchBarBounds.self, value: .bounds) { $0 }
    }

    @ViewBuilder private func status(_ request: Request) -> some View {
        if request.term.count < 3 {
            ContentUnavailableView("Search All Episodes", systemImage: "magnifyingglass",
                                   description: Text("Enter at least 3 characters."))
        } else if response?.request != request {
            ProgressView("Searching…")
        } else if case let .success(episodes) = response?.result {
            if episodes.isEmpty { ContentUnavailableView.search(text: request.term) }
        } else if case let .failure(error) = response?.result {
            ContentUnavailableView { Label("Couldn’t Search Episodes", systemImage: "exclamationmark.circle") }
                description: { Text(LibraryError.message(for: error)) }
                actions: { Button("Try Again") { retry += 1 } }
        }
    }

    @ViewBuilder private func results(_ request: Request) -> some View {
        if response?.request == request, case let .success(episodes) = response?.result {
            ForEach(episodes) { episode in
                EpisodeListRow(episode: episode, source: .search, rows: episodes, openShow: openShow) {
                    openDetails(episode, .searchResults(episodes.map(\.offlineMetadata)))
                }
            }
        }
    }
}
