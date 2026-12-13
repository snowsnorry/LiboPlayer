import SwiftUI

struct EpisodeSearchScreen: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accentFillLabelColor) private var accentFillLabelColor
    let header: TabHeader
    let archiveError: String?
    let retryArchive: () -> Void
    let navigate: (LibraryRoute) -> Void

    private enum Scope { case catalog, library }
    private enum Phase { case idle, editing, submitted }
    @State private var query = ""
    @State private var scope = Scope.catalog
    @State private var filter = SearchResults.Filter.top
    @State private var phase = Phase.idle
    @FocusState private var focused: Bool
    @State private var retry = 0
    @State private var response: (request: Request, result: Result<SearchResults, Error>)?
    @State private var fieldHeight: CGFloat = 52
    @State private var titleHeight: CGFloat = 0

    private struct Request: Equatable {
        let term: String
        let scope: Scope
        let session: ObjectIdentifier
        let retry: Int
        let shows: [Show]
        let episodes: [Episode]
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let local = scope == .library && !term.isEmpty
        let request = Request(term: term, scope: scope, session: ObjectIdentifier(library.session), retry: retry,
                              shows: local ? library.followedShows : library.shows,
                              episodes: local ? library.feed + library.savedEpisodes + library.collection.downloaded : [])
        let list = List {
            if phase == .idle && isPhone {
                header.row.hidden()
                    .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
            }
            Section {
                if request.term.isEmpty {
                    if isPhone && scope == .library {
                        Text("Search favorites, saved and downloaded episodes")
                            .font(.subheadline).foregroundStyle(.secondary).listRowSeparator(.hidden)
                    } else if library.ready {
                        SearchCategories(categories: library.session.categories, navigate: navigate)
                            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                    } else if library.busy {
                        loading("Loading shows…")
                    } else {
                        Button("Load Shows") { Task { await library.refresh() } }
                    }
                } else {
                    results(request)
                }
            } header: {
                if phase == .idle && isPhone {
                    Color.clear.frame(height: fieldHeight)
                        .anchorPreference(key: SearchBarBounds.self, value: .bounds) { $0 }
                        .listRowInsets(EdgeInsets())
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.never)
        Group {
            if #available(iOS 26, *) {
                list.safeAreaBar(edge: .top, spacing: 0) { searchBarContent }
                    .scrollEdgeEffectStyle(phase == .idle ? .soft : .hard, for: .top)
            } else {
                list.safeAreaInset(edge: .top, spacing: 0) { searchBarContent.background(.bar) }
            }
        }
        .overlayPreferenceValue(SearchBarBounds.self) { anchor in
            GeometryReader { viewport in
                searchHeader(width: viewport.size.width, space: anchor.map { max(0, viewport[$0].minY) } ?? 0)
            }
        }
        .task(id: request) {
            guard response?.request != request else { return }
            response = nil
            guard !request.term.isEmpty else { return }
            if request.scope == .library {
                let result = await SearchResults.library(term: request.term, shows: request.shows, episodes: request.episodes)
                if !Task.isCancelled { response = (request, .success(result)) }
                return
            }
            guard request.term.count >= 3 else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let source = try await library.sessionForRequest()
                try Task.checkCancellation()
                let result = try await source.searchCatalog(request.term)
                try Task.checkCancellation()
                response = (request, .success(SearchResults(term: request.term, shows: request.shows, remote: result)))
            } catch {
                if !Task.isCancelled { response = (request, .failure(error)) }
            }
        }
    }

    // Keep the focused field in its overlay while the list scrolls under both rows.
    private var searchBarContent: some View {
        VStack(spacing: 0) {
            if phase != .idle || !isPhone { Color.clear.frame(height: fieldHeight) }
            if phase == .submitted || (isPhone && phase == .editing) {
                Group {
                    if phase == .editing {
                        Picker("Search Scope", selection: $scope) {
                            Text("All Shows").tag(Scope.catalog)
                            Text("Library").tag(Scope.library)
                        }
                        .pickerStyle(.segmented)
                    } else {
                        resultFilters
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .padding(.bottom, 6)
            }
        }
    }

    private func searchHeader(width: CGFloat, space: CGFloat) -> some View {
        let expanded = isPhone && phase == .idle
        let travel: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.22)
        return VStack(spacing: 0) {
            if isPhone {
                header.row
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
                    .opacity(expanded ? 1 : 0)
                    .frame(height: min(titleHeight, space), alignment: .bottom)
                    .frame(height: space, alignment: .top)
                    .allowsHitTesting(expanded && space > 0)
                    .accessibilityHidden(!expanded || space <= 0)
            }
            searchField(width: width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
        }
        .frame(maxWidth: .infinity)
        .animation(travel, value: expanded)
    }

    private func searchField(width: CGFloat) -> some View {
        let compact = width < 500
        let scopeWidth = compact ? CGFloat(100) : max(254, (width - 44) * 0.35)
        return HStack(spacing: isPhone ? 8 : 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Shows and Episodes", text: $query,
                          prompt: Text("Shows and Episodes").foregroundColor(.secondary))
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit {
                        guard !term.isEmpty else { return }
                        phase = .submitted
                        if !isPhone { focused = false }
                    }
                    .onChange(of: query) {
                        guard !isPhone else { return }
                        phase = .editing
                        if term.isEmpty { filter = .top }
                    }
                    .onChange(of: focused) {
                        if focused { phase = .editing }
                    }
                    .overlay(alignment: .leading) {
                        if phase == .submitted {
                            // Reserve the rendered query width without putting the scope into editable text.
                            HStack(spacing: 4) {
                                Text(query).hidden().layoutPriority(1)
                                Text(scope == .catalog ? "in all shows" : "in library")
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .allowsHitTesting(false)
                        }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.secondary)
                            .frame(width: 36, height: 44)
                    }
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background { searchBackground }
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            if !isPhone {
                HStack(spacing: 0) {
                    scopeButton(.catalog, "All Shows", icon: "globe", compact: compact)
                    scopeButton(.library, "Library", icon: "books.vertical", compact: compact)
                }
                .padding(.horizontal, 4)
                .frame(width: scopeWidth)
                .background { searchBackground }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Search Scope")
            } else if phase != .idle {
                Button {
                    focused = false
                    query = ""
                    scope = .catalog
                    filter = .top
                    phase = .idle
                } label: {
                    Image(systemName: "xmark").font(.title2.weight(.medium))
                        .frame(width: 44, height: 44)
                        .background {
                            if #available(iOS 26, *) {
                                Color.clear.glassEffect(.regular.interactive(), in: Circle())
                            } else {
                                Circle().fill(.regularMaterial)
                            }
                        }
                }
                .foregroundStyle(.primary)
                .accessibilityLabel("Close search")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    @ViewBuilder private var searchBackground: some View {
        if #available(iOS 26, *), !isPhone || phase != .idle {
            Color.clear.glassEffect(.regular, in: Capsule())
        } else {
            RoundedRectangle(cornerRadius: isPhone && phase == .idle ? 14 : 24)
                .fill(Color(uiColor: .secondarySystemFill))
        }
    }

    private func scopeButton(_ choice: Scope, _ title: LocalizedStringKey, icon: String, compact: Bool) -> some View {
        Button {
            scope = choice
        } label: {
            Group {
                if compact { Image(systemName: icon) } else { Text(title) }
            }
            .font(.subheadline)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background {
                if scope == choice {
                    Capsule().fill(Color(uiColor: .systemBackground).opacity(0.85))
                        .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(scope == choice ? .isSelected : [])
    }

    private var resultFilters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(SearchResults.Filter.allCases, id: \.self) { choice in
                    Button {
                        filter = choice
                    } label: {
                        Text(choice.title)
                            .font(.headline)
                            .foregroundStyle(filter == choice ? accentFillLabelColor : .primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 40)
                            .background(filter == choice ? Color.purple : .clear, in: Capsule())
                    }
                    .accessibilityAddTraits(filter == choice ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private func results(_ request: Request) -> some View {
        let local = request.scope == .library
        let result = response?.request == request ? response?.result : nil
        let matches = (try? result?.get()) ?? SearchResults(term: request.term, shows: request.shows)
        let rows = matches.visibleRows(filter)
        ForEach(rows) { row in
            switch row {
            case .show(let show):
                SearchShowRow(show: show) { navigate(.show(show)) }
            case .episode(let episode):
                EpisodeListRow(episode: episode, source: .search, rows: matches.episodes,
                               searchTerm: request.term,
                               openShow: { navigate(.show($0)) }) {
                    navigate(.episode(episode, .search, context: .searchResults(matches.episodes.map(\.offlineMetadata))))
                }
            }
        }
        if local && result == nil && filter != .shows {
            loading("Searching…")
        } else if local && !library.ready {
            if library.busy {
                loading("Loading shows…")
            } else {
                failure(AppLocalization.string("Only locally available results are shown.")) {
                    Task { await library.refresh() }
                }
            }
        } else if local && filter != .shows && !library.archiveReady {
            if let archiveError {
                failure(archiveError, retry: retryArchive)
            } else {
                loading("Loading episodes…")
            }
        } else if !local && !library.ready && (request.term.count < 3 || filter == .shows) {
            if library.busy {
                loading("Loading shows…")
            } else {
                Button("Load Shows") { Task { await library.refresh() } }
            }
        } else if !local && request.term.count < 3 && filter != .shows {
            Text("Enter at least 3 characters to search episodes.")
                .foregroundStyle(.secondary).font(.subheadline).listRowSeparator(.hidden)
        } else if !local && request.term.count >= 3 && filter != .shows && result == nil {
            loading("Searching…")
        } else if !local, filter != .shows, case .failure(let error) = result {
            failure(LibraryError.message(for: error)) { retry += 1 }
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: request.term).listRowSeparator(.hidden)
        }
    }

    private func loading(_ title: LocalizedStringKey) -> some View {
        ProgressView(title).frame(maxWidth: .infinity).padding().listRowSeparator(.hidden)
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Text(message).foregroundStyle(.secondary)
            Button("Try Again", action: retry)
        }
        .frame(maxWidth: .infinity).listRowSeparator(.hidden)
    }
}

private extension SearchResults.Filter {
    var title: LocalizedStringKey {
        switch self {
        case .top: "Top"
        case .shows: "Shows"
        case .episodes: "Episodes"
        }
    }
}

private struct SearchShowRow: View {
    let show: Show
    let openShow: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: openShow) {
                HStack(spacing: 12) {
                    Cover(artwork: show.artwork, radius: 8).frame(width: 76)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(show.name).font(.headline)
                        Text("Show").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ShowFollowButton(show: show).labelStyle(.iconOnly).buttonStyle(.borderless)
                .font(.title3).tint(.purple).frame(width: 44, height: 44)
        }
        .padding(.vertical, 6)
        .contextMenu {
            ShowFollowButton(show: show)
            Button("Go to Show", systemImage: "dot.radiowaves.left.and.right", action: openShow)
        }
    }
}
