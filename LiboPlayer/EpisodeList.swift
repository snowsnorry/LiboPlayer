import SwiftUI

struct EpisodeList: View {
    @Environment(PodcastPlayer.self) private var player
    let episodes: [Episode]
    let source: QueueSource
    @Binding var query: EpisodeQuery
    let search: CatalogSearchSession
    let openShow: ((Show) -> Void)?
    var show: Show? = nil
    let openDetails: (Episode, EpisodeListContext) -> Void

    private var resolvedQuery: EpisodeQuery {
        var result = query
        result.season = query.resolvedSeason(in: episodes)
        return result
    }

    var body: some View {
        let currentQuery = resolvedQuery
        let results = currentQuery.results(in: episodes, isFinished: player.isFinished)
        List {
            if let show {
                ShowHeader(show: show)
                    .id(CatalogScrollAnchor.top)
                    .listRowSeparator(.hidden)
                if seasonNumbers.count > 1 {
                    seasonMenu
                        .listRowSeparator(.hidden)
                }
            }
            ForEach(results) { episode in
                EpisodeListRow(episode: episode, source: source, rows: results, openShow: openShow) {
                    openDetails(episode, .catalog(currentQuery))
                }
            }
            if episodes.isEmpty, show != nil {
                ContentUnavailableView("No Episodes Yet", systemImage: "waveform")
            } else if results.isEmpty, !episodes.isEmpty {
                ContentUnavailableView("No Matching Episodes", systemImage: "magnifyingglass",
                                       description: Text("Try another title or listening status."))
            }
        }
        .listStyle(.plain)
        .modifier(EpisodeListAnimation(ids: results.map(\.id)))
        .onChange(of: seasonNumbers, initial: true) {
            if show != nil && seasonNumbers.count < 2 { query.season = nil }
            else if case .numbered(let n) = query.season, !seasonNumbers.contains(n) { query.season = nil }
        }
        .onChange(of: hasOther, initial: true) {
            if !hasOther && query.season == .other { query.season = nil }
        }
        .modifier(CatalogSearchPanel(text: $query.title, query: query, prompt: "Search episode titles",
                                     firstEpisodeID: results.first?.id,
                                     isEpisodeCollection: source == .saved || source == .downloaded,
                                     search: search))
    }

    private var seasonNumbers: [Int] {
        guard show != nil else { return [] }
        return Set(episodes.compactMap(\.season)).sorted(by: >)
    }

    private var hasOther: Bool { show != nil && episodes.contains { $0.season == nil } }

    private func seasonTitle(_ selection: EpisodeQuery.Season?) -> String {
        switch selection {
        case nil, .latest: AppLocalization.string("All Seasons")
        case .other: AppLocalization.string("Other")
        case .numbered(let number):
            AppLocalization.string("Season \(number)")
        }
    }

    private var seasonMenu: some View {
        Menu {
            Picker("Season", selection: Binding(get: { query.resolvedSeason(in: episodes) }, set: { query.season = $0 })) {
                Section {
                    Text("All Seasons").tag(EpisodeQuery.Season?.none)
                }
                Section {
                    ForEach(seasonNumbers, id: \.self) { number in
                        Text(seasonTitle(.numbered(number))).tag(Optional(EpisodeQuery.Season.numbered(number)))
                    }
                    if hasOther { Text("Other").tag(Optional(EpisodeQuery.Season.other)) }
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack {
                Text(seasonTitle(query.resolvedSeason(in: episodes)))
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .font(.headline)
            .frame(minHeight: 44)
        }
    }
}

private struct ShowHeader: View {
    let show: Show
    @State private var expanded = false
    @State private var summary: AttributedString?
    @State private var fullSummary: AttributedString?

    var body: some View {
        VStack(spacing: 10) {
            Cover(artwork: show.artwork, radius: 8)
                .frame(width: 160, height: 160)
                .shadow(color: .black.opacity(0.15), radius: 14, y: 5)
            Text(show.name).font(.title.bold()).accessibilityAddTraits(.isHeader)
            if let summary {
                Text(summary).foregroundStyle(.secondary).lineLimit(3)
                Button("More") { expanded = true }
                    .buttonStyle(.borderless)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .task(id: show) {
            let short = show.shortDescription.flatMap(StudioDescription.readableText)
            let full = show.fullDescription.flatMap(StudioDescription.readableText)
            summary = short ?? full
            fullSummary = full ?? short
        }
        .sheet(isPresented: $expanded) {
            VStack(spacing: 0) {
                PanelCloseButton { expanded = false }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                ScrollView {
                    Text(fullSummary ?? "")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}

struct HidePlayedButton: View {
    @Binding var hidesPlayed: Bool

    var body: some View {
        Button {
            hidesPlayed.toggle()
        } label: {
            Label {
                Text("Hide Played Episodes")
            } icon: {
                hidesPlayed ? Image(systemName: "checkmark") : Image(.menuCheckmarkSpace)
            }
        }
        .accessibilityAddTraits(hidesPlayed ? .isSelected : [])
    }
}

struct EpisodeFilterMenu: View {
    @Binding var hidesPlayed: Bool
    var inListHeader = false

    var body: some View {
        Menu {
            HidePlayedButton(hidesPlayed: $hidesPlayed)
        } label: {
            icon.opacity(inListHeader ? 0 : 1)
                .contentShape(.rect)
        }
        // A pinned List header can keep the menu's source label hidden after dismissal.
        // Draw the glyph outside that transition while the native menu handles taps.
        .overlay {
            if inListHeader {
                icon.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .accessibilityLabel("Filter episodes")
        .accessibilityValue(hidesPlayed ? Text("Unplayed") : Text("All"))
    }

    private var icon: some View {
        Label("Filter episodes", systemImage: hidesPlayed
              ? "line.3.horizontal.decrease.circle.fill"
              : "line.3.horizontal.decrease.circle")
            .labelStyle(.iconOnly)
            .environment(\.symbolVariants, .none)
            .font(.title2)
            .foregroundStyle(.blue)
            .frame(minWidth: 44, minHeight: 44)
    }
}

struct EpisodeListRow: View {
    enum Layout { case list, carousel, premiere, weekly }

    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.dynamicTypeSize) private var typeSize
    let episode: Episode
    let source: QueueSource
    let rows: [Episode]
    var layout: Layout = .list
    var searchTerm: String? = nil
    var listeningDate: String? = nil
    let openShow: ((Show) -> Void)?
    let openDetails: () -> Void
    @ScaledMetric(relativeTo: .caption) private var playedMarkHeight: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) private var statusHeight: CGFloat = 12
    @State private var coverColor: Color?
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var showsMenu: Bool { isPad || layout == .weekly }
    private var secondaryColor: Color { layout == .weekly ? .white.opacity(0.82) : .secondary }
    private var rowInsets: EdgeInsets {
        guard layout == .list else { return EdgeInsets() }
        let horizontal: CGFloat = isPad ? 24 : 16
        let vertical: CGFloat = isPad ? 10 : 19
        return EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
    }
    private var coverSize: CGFloat {
        switch layout {
        case .list: 76
        case .carousel: 90
        case .premiere, .weekly: 0
        }
    }
    private let spacing: CGFloat = 12

    var body: some View {
        let show = library.show(for: episode)
        let artwork = episode.artwork ?? show?.artwork ?? player.currentShow.flatMap { $0.id == episode.showID ? $0.artwork : nil }
        let played = player.isFinished(episode)
        let previewShape = RoundedRectangle(cornerRadius: layout == .weekly ? 20 : 16)
        // Give List one row per episode so it can skip evaluating offscreen bodies.
        VStack(spacing: 0) {
            if layout == .weekly {
                content(show: show, artwork: artwork, played: played)
                    .padding(16)
                    .environment(\.colorScheme, .dark)
                    .background(coverColor ?? Color(white: 0.22), in: previewShape)
                    .onChange(of: artwork) { coverColor = nil }
            } else {
                content(show: show, artwork: artwork, played: played)
                    .opacity(played ? 0.75 : 1)
                    .background {
                        if layout == .carousel { previewShape.fill(Color(uiColor: .systemBackground)) }
                    }
            }
        }
        .contentShape(Rectangle())
        .contentShape(.contextMenuPreview, previewShape)
        .contextMenu { episodeActions }
        .swipeActions(edge: .leading) {
            EpisodePlayedButton(episode: episode).labelStyle(.iconOnly).tint(.purple)
            if player.queue.manual.contains(where: { $0.id == episode.id }) {
                RemoveFromQueueAction(episode: episode).labelStyle(.iconOnly).tint(.red)
            } else {
                PlayNextAction(episode: episode)
                    .labelStyle(.iconOnly).tint(Color(red: 0.72, green: 0.49, blue: 0.02))
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            EpisodeDownloadButton(episode: episode).labelStyle(.iconOnly)
            EpisodeSaveButton(episode: episode).labelStyle(.iconOnly)
        }
        .listRowInsets(EdgeInsets())
    }

    private func content(show: Show?, artwork: String?, played: Bool) -> some View {
        Button(action: openDetails) {
            HStack(alignment: .top, spacing: spacing) {
                if coverSize > 0 {
                    Cover(artwork: artwork, radius: 8).frame(width: coverSize)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if layout == .weekly {
                        Color.clear.aspectRatio(1 / 0.6, contentMode: .fit)
                            .overlay {
                                Cover(artwork: artwork, radius: 8) { image in
                                    coverColor = CoverTint.sample(image)?.weeklyBackground
                                }
                            }
                            .padding(.horizontal, -16)
                            .padding(.bottom, 10)
                    }
                    if layout != .premiere {
                        metadata(openShow == nil ? nil : show, played: played)
                    }
                    title(played: played)
                    if layout == .weekly {
                        Text(summary)
                            .font(.subheadline)
                            .foregroundStyle(secondaryColor)
                            .lineLimit(3, reservesSpace: true)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 4)
                    } else if let searchTerm, !episode.name.localizedStandardContains(searchTerm),
                              let excerpt = searchExcerpt(for: searchTerm) {
                        Text(excerpt)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if case .show = source, let text = episode.description.flatMap(StudioDescription.readableText) {
                        Text(text)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Color.clear.frame(height: 44)
                }
            }
            .padding(rowInsets)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Open episode details")
        .overlay(alignment: .bottom) {
            HStack(spacing: 4) {
                EpisodePlaybackButton(episode: episode, source: source, following: {
                    player.candidates(after: episode, from: source, in: rows)
                }, onArtwork: layout == .weekly)
                Spacer(minLength: 0)
                status(played: played)
                    .fixedSize()
                if showsMenu {
                    Menu { episodeActions } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: statusHeight, weight: .semibold))
                            .foregroundStyle(secondaryColor)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More")
                    .accessibilityValue(Text(verbatim: episode.name))
                }
            }
            .padding(.leading, coverSize > 0 ? coverSize + spacing : 0)
            .padding(rowInsets)
        }
    }

    private var summary: String {
        guard let text = episode.description.flatMap(StudioDescription.readableText) else { return "" }
        return String(text.characters).split(whereSeparator: { $0.isNewline }).joined(separator: " ")
    }

    private func searchExcerpt(for term: String) -> AttributedString? {
        let text = summary
        guard let match = text.localizedStandardRange(of: term) else { return nil }
        let start = text.index(match.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
        let prefix = (start == text.startIndex ? "" : "…") + text[start..<match.lowerBound]
        var highlight = AttributedString(text[match])
        highlight.inlinePresentationIntent = .stronglyEmphasized
        return AttributedString(prefix) + highlight + AttributedString(text[match.upperBound...].prefix(120))
    }

    @ViewBuilder private func title(played: Bool) -> some View {
        let started = played || player.history.hasStarted(episode)
        let lines = typeSize.isAccessibilitySize ? 4 : 2
        let label = Text(episode.name)
            .font(.body.weight(started ? .regular : .semibold))
            .foregroundStyle(.primary)
        Group {
            if layout == .premiere { label }
            else { label.lineLimit(lines, reservesSpace: layout == .weekly) }
        }
        .fixedSize(horizontal: false, vertical: true)
        if library.unavailableIDs.contains(episode.id) { Text("Unavailable").font(.caption).foregroundStyle(.secondary) }
    }

    private func status(played: Bool) -> some View {
        HStack(spacing: 8) {
            if layout == .premiere && played {
                statusIcon("checkmark", height: playedMarkHeight).accessibilityLabel(Text(LocalizedStringResource("episode.status.played", defaultValue: "Played")))
            }
            if library.isSaved(episode.id) {
                statusIcon("bookmark.fill", height: statusHeight).accessibilityLabel(Text(LocalizedStringResource("episode.status.saved", defaultValue: "Saved")))
            }
            if let download = library.collection.downloadsInProgress[episode.id] {
                EpisodeDownloadRing(download: download)
            } else if library.collection.localURL(episode.id) != nil {
                statusIcon("arrow.down.circle.fill", height: statusHeight).accessibilityLabel(Text(LocalizedStringResource("episode.status.downloaded", defaultValue: "Downloaded")))
            }
        }
        .font(.caption)
        .foregroundStyle(secondaryColor)
    }

    @ViewBuilder private var episodeActions: some View {
        EpisodeMenuActions(episode: episode, openDetails: openDetails, openShow: openShow)
        if source == .history {
            Divider()
            Button("Remove from History", systemImage: "trash", role: .destructive) {
                library.removeFromHistory(episode)
            }
        }
    }

    private func statusIcon(_ name: String, height: CGFloat) -> some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .fixedSize()
    }

    private func metadata(_ show: Show?, played: Bool) -> some View {
        HStack(spacing: 5) {
            if played { statusIcon("checkmark", height: playedMarkHeight).accessibilityLabel(Text(LocalizedStringResource("episode.status.played", defaultValue: "Played"))) }
            if let listeningDate {
                Text(verbatim: listeningDate).layoutPriority(1)
            } else if episode.published > 0 {
                Text(Date(timeIntervalSince1970: episode.published), format: .dateTime.day().month().year())
                    .layoutPriority(1)
            }
            if let show {
                if listeningDate != nil || episode.published > 0 { Text("·").accessibilityHidden(true) }
                Text(show.name).lineLimit(1)
            }
        }
        .font(.caption)
        .foregroundStyle(secondaryColor)
        .lineLimit(layout == .list ? nil : 1)
    }
}

struct EpisodeMenuActions: View {
    @Environment(PodcastLibrary.self) private var library
    let episode: Episode
    let openDetails: (() -> Void)?
    let openShow: ((Show) -> Void)?

    var body: some View {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let show = openShow == nil ? nil : library.show(for: episode)
        ControlGroup {
            EpisodeDownloadButton(episode: episode)
            EpisodeSaveButton(episode: episode)
            if !isPad { shareLink }
        }
        Divider()
        QueueMenuActions(episode: episode)
        EpisodePlayedButton(episode: episode)
        if openDetails != nil || show != nil { Divider() }
        if let openDetails {
            Button("Go to Episode", systemImage: "info.square", action: openDetails)
        }
        if let openShow, let show {
            Button("Go to Show", systemImage: "dot.radiowaves.left.and.right") { openShow(show) }
        }
        if isPad { shareLink }
    }

    private var shareLink: some View {
        ShareLink(item: StudioSite.home.appending(queryItems: [URLQueryItem(name: "start", value: "item_\(episode.id)")])) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }
}

private struct EpisodePlayedButton: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    let episode: Episode

    var body: some View {
        let played = player.isFinished(episode)
        let title: LocalizedStringKey = played ? "Mark as Unplayed" : "Mark as Played"
        Button(title, systemImage: played ? "arrow.counterclockwise" : "checkmark") {
            player.mark(episode, played: !played)
        }
        .disabled(library.busy || library.updatingPlayed.contains(episode.id))
    }
}

struct EpisodeSaveButton: View {
    @Environment(PodcastLibrary.self) private var library
    let episode: Episode

    var body: some View {
        let saved = library.isSaved(episode.id)
        let title: LocalizedStringKey = saved ? "Unsave" : "Save"
        Button {
            library.setSaved(!saved, for: episode)
        } label: {
            Label(title, systemImage: saved ? "bookmark.slash" : "bookmark")
        }
        .tint(.yellow)
    }
}

struct EpisodeDownloadButton: View {
    @Environment(PodcastLibrary.self) private var library
    let episode: Episode

    var body: some View {
        let downloaded = library.collection.localURL(episode.id) != nil
        if !library.hasAccess(to: episode) {
            Button("Download", image: .lockedDownload) {}
                .tint(.gray)
                .disabled(true)
                .accessibilityValue(Text("Subscription required"))
        } else if downloaded || !library.unavailableIDs.contains(episode.id) {
            let downloading = library.collection.downloadsInProgress[episode.id] != nil
            Button {
                Task { await library.toggleDownload(episode) }
            } label: {
                if downloaded { Label("Remove Download", systemImage: "trash") }
                else if downloading { Label("Downloading…", systemImage: "ellipsis.circle") }
                else { Label("Download", systemImage: "arrow.down.circle") }
            }
            .disabled(downloading)
            .tint(downloaded ? .red : .blue)
        }
    }
}

struct EpisodePlaybackButton: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    let episode: Episode
    let source: QueueSource
    var following: () -> [Episode]? = { nil }
    var prominentHeight: CGFloat? = nil
    var onArtwork = false

    var body: some View {
        let isCurrent = player.current?.id == episode.id
        let playing = isCurrent && player.canPause
        let loading = isCurrent && player.loading
        let position = player.playbackPosition(for: episode)
        let replay = player.isFinished(episode) && position == 0
        let duration = isCurrent && player.duration > 0 ? player.duration : episode.duration
        let hasDuration = duration.isFinite && duration > 0
        let hasProgress = hasDuration && position > 0 && position < duration
        let remainingTime = hasDuration ? Duration.seconds(max(1, ceil((duration - position) / 60)) * 60) : nil
        Button { player.toggle(episode, from: source, following: following()) } label: {
            HStack(spacing: 6) {
                if loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: icon(playing: playing, replay: replay))
                }
                if hasProgress {
                    ProgressView(value: position, total: duration)
                        .progressViewStyle(.linear)
                        .tint(onArtwork ? .white : .purple)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                }
                if let remainingTime {
                    Text(remainingTime, format: .units(allowed: [.hours, .minutes], width: .narrow))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .font(prominentHeight == nil ? .subheadline.weight(.semibold) : .headline)
            .foregroundStyle(onArtwork ? Color.white : (episode.locked ? Color.secondary : Color.purple))
            .padding(.horizontal, prominentHeight == nil ? 12 : 16)
            .padding(.vertical, 6)
            .frame(minWidth: prominentHeight, minHeight: prominentHeight)
            .background(onArtwork ? Color.white.opacity(0.18) : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading || episode.locked || library.unavailableIDs.contains(episode.id))
        .accessibilityLabel(label(playing: playing, loading: loading, replay: replay))
        .accessibilityValue(timeLabel(remainingTime, hasProgress: hasProgress))
    }

    private func icon(playing: Bool, replay: Bool) -> String {
        if episode.locked { return "lock.fill" }
        if playing { return "pause.fill" }
        return replay ? "arrow.clockwise" : "play.fill"
    }

    private func label(playing: Bool, loading: Bool, replay: Bool) -> Text {
        if episode.locked { return Text("Subscription required") }
        if loading { return Text("Loading audio…") }
        if playing { return Text("Pause") }
        return replay ? Text("Replay") : Text("Play")
    }

    private func timeLabel(_ remainingTime: Duration?, hasProgress: Bool) -> Text {
        guard let remainingTime else { return Text("") }
        let time = remainingTime.formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(AppLocalization.locale))
        return hasProgress ? Text("\(time) left") : Text(verbatim: time)
    }
}

private struct EpisodeDownloadRing: View {
    let download: EpisodeDownload

    var body: some View {
        Group {
            if let fraction = download.fractionCompleted {
                ZStack {
                    Circle().stroke(.quaternary, lineWidth: 2)
                    Circle().trim(from: 0, to: fraction)
                        .stroke(.purple, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Downloading…")
        .accessibilityValue(download.fractionCompleted.map {
            Text($0, format: .percent.precision(.fractionLength(0)))
        } ?? Text(""))
    }
}

private struct PlayNextAction: View {
    @Environment(PodcastPlayer.self) private var player
    let episode: Episode

    var body: some View {
        if !episode.locked, player.current?.id != episode.id, player.queue.manual.first?.id != episode.id {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                player.enqueue(episode, first: true)
            }
        }
    }
}

private struct RemoveFromQueueAction: View {
    @Environment(PodcastPlayer.self) private var player
    let episode: Episode

    var body: some View {
        Button("Remove from Queue", systemImage: "text.badge.xmark") {
            player.remove(episode, from: .manual)
        }
    }
}

struct QueueMenuActions: View {
    @Environment(PodcastPlayer.self) private var player
    let episode: Episode

    var body: some View {
        if !episode.locked, player.current?.id != episode.id {
            PlayNextAction(episode: episode)
            if player.queue.manual.contains(where: { $0.id == episode.id }) {
                RemoveFromQueueAction(episode: episode)
            } else if !player.queue.manual.isEmpty {
                Button("Add to Queue", systemImage: "text.append") {
                    player.enqueue(episode, first: false)
                }
            }
        }
    }
}
