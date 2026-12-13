import SwiftUI

struct HistoryScreen: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.scenePhase) private var phase
    @Environment(\.calendar) private var calendar
    @Environment(\.accentFillLabelColor) private var accentFillLabelColor
    @State private var now = Date()
    @State private var search = CatalogSearchSession()
    @State private var confirmingRemoval = false
    @Binding var query: EpisodeQuery
    let browseShows: () -> Void
    let openDetails: (Episode) -> Void
    let openShow: (Show) -> Void

    var body: some View {
        let archive = library.entries.listeningArchive(member: library.libraryMember, shows: library.shows)
        let groups = HistoryItem.groups(archive, now: now, calendar: calendar, query: query, isFinished: player.isFinished)
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.items) { item in
                        let episode = library.currentEpisode(item.episode)
                        EpisodeListRow(episode: episode, source: .history, rows: [],
                                       listeningDate: group.id.label(for: item.date), openShow: openShow) {
                            openDetails(episode)
                        }
                    }
                } header: {
                    group.id.title.font(.headline).foregroundStyle(.primary).textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .modifier(EpisodeListAnimation(ids: groups.flatMap { $0.items.map(\.id) }))
        .overlay {
            if archive.isEmpty { emptyHistory }
            else if groups.isEmpty {
                ContentUnavailableView("No Matching Episodes", systemImage: "magnifyingglass",
                                       description: Text("Try another title or listening status."))
            }
        }
        .modifier(CatalogSearchPanel(text: $query.title, query: query, prompt: "Search history",
                                     firstEpisodeID: groups.first?.items.first?.id,
                                     isEpisodeCollection: true, search: search))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !archive.isEmpty && !search.isPresented {
                    CatalogSearchButton(prompt: "Search history") { search.open() }
                }
                Menu {
                    HidePlayedButton(hidesPlayed: $query.hidesPlayed)
                    Divider()
                    Button("Clear Listening History", systemImage: "trash", role: .destructive) {
                        confirmingRemoval = true
                    }
                    .disabled(archive.isEmpty)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .alert("Clear all listening history?", isPresented: $confirmingRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { library.clearListeningHistory() }
        } message: {
            Text("All listening history will be removed from synced devices. Playback positions and played status will be kept.")
        }
        .onChange(of: archive.isEmpty) { _, empty in
            if empty {
                confirmingRemoval = false
                search.close(text: &query.title)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
        .onChange(of: phase) { if phase == .active { now = Date() } }
    }

    private var emptyHistory: some View {
        ContentUnavailableView {
            Label("No Listening History", systemImage: "clock.arrow.circlepath")
        } description: {
            Text("Episodes you listen to will appear here.")
        } actions: {
            Button(action: browseShows) {
                Text("Explore Podcasts").foregroundStyle(accentFillLabelColor)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
        }
    }
}

private extension HistoryItem.Period {
    var title: Text {
        switch self {
        case .today: Text("Today")
        case .yesterday: Text("Yesterday")
        case .week: Text("Last 7 Days")
        case .month(let date):
            Text(verbatim: date.formatted(.dateTime.month(.wide).year().locale(AppLocalization.locale))
                .capitalized(with: AppLocalization.locale))
        }
    }

    func label(for date: Date) -> String {
        let format = Date.FormatStyle.dateTime.locale(AppLocalization.locale)
        switch self {
        case .today, .yesterday: return date.formatted(format.hour().minute())
        case .week: return date.formatted(format.weekday(.wide)).capitalized(with: AppLocalization.locale)
        case .month: return date.formatted(format.day().month(.wide))
        }
    }
}
