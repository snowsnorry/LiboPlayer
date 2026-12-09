import SwiftUI
import UIKit

struct HomePage: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    let section: HomeSection?
    var tabHeader: TabHeader? = nil
    let navigate: (LibraryRoute) -> Void
    @State private var seasonError: String?
    @State private var retry = 0

    private var home: StudioHome { library.home }
    private var topShows: [Show] { library.topShows }
    private func rows(for section: HomeSection) -> [Episode] {
        library.homeEpisodes(for: section, player: player)
    }

    var body: some View {
        if let section {
            detail(section)
                .listScreenTitle(Text(verbatim: section.title(in: home)))
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    tabHeader
                    shelves
                }
            }
            .refreshable { await library.refresh() }
        }
    }

    private var shelves: some View {
        LazyVStack(alignment: .leading, spacing: 24) {
            episodeShelf(.listening)
            ForEach(home.selections) { selection in
                episodeShelf(.selection(selection.id), selection: selection)
            }
            episodeShelf(.editors)
            if !home.investigations.isEmpty {
                shelf(.investigations, count: home.investigations.count) {
                    rail { ForEach(home.investigations) { investigationTile($0).frame(width: cardWidth) } }
                }
            }
            episodeShelf(.weekly)
            if !topShows.isEmpty {
                shelf(.top, count: topShows.count) {
                    rail {
                        ForEach(topShows) { show in
                            tile(show.name, artwork: show.artwork) { navigate(.show(show)) }.frame(width: cardWidth)
                        }
                    }
                }
            }
            header(.allShows, count: library.shows.count)
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder private func detail(_ section: HomeSection) -> some View {
        switch section {
        case .top:
            ScrollView { ShowGrid(shows: topShows) { navigate(.show($0)) } }
        case .investigations:
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), alignment: .top)], alignment: .leading, spacing: 16) {
                    ForEach(home.investigations) { investigationTile($0) }
                }.padding(.horizontal)
            }
        case .investigation(let id):
            let season = home.investigations.first { $0.id == id }
            Group {
                if let season, library.episodes[season.showID] != nil { episodeList(section) }
                else if let seasonError {
                    ContentUnavailableView { Text(seasonError) } actions: { Button("Retry Loading Episodes") { retry += 1 } }
                } else { ProgressView() }
            }
            .task(id: "\(id)-\(ObjectIdentifier(library.session))-\(retry)") {
                seasonError = nil
                do {
                    guard let season, let show = library.shows.first(where: { $0.id == season.showID }) else { throw LibraryError.missingResource }
                    try await library.load(show)
                } catch { if !Task.isCancelled { seasonError = LibraryError.message(for: error) } }
            }
        default: episodeList(section)
        }
    }

    private func episodeList(_ section: HomeSection) -> some View {
        let episodes = rows(for: section)
        return List {
            ForEach(episodes) { row($0, in: episodes) }
            if case .selection(let id) = section, let selection = home.selections.first(where: { $0.id == id }) {
                itemStatus(selection, inShelf: false)
            }
        }
        .listStyle(.plain)
        .modifier(EpisodeListAnimation(ids: episodes.map(\.id)))
    }

    private func row(_ episode: Episode, in rows: [Episode]) -> some View {
        EpisodeListRow(episode: episode, source: .home, rows: rows, openShow: { navigate(.show($0)) }) {
            details(episode, rows)
        }
    }

    private func details(_ episode: Episode, _ rows: [Episode]) {
        navigate(.episode(episode, .home, context: .orderedResults(rows.map(\.offlineMetadata))))
    }

    @ViewBuilder private func itemStatus(_ selection: StudioHome.Selection, inShelf: Bool) -> some View {
        let needsRetry = selection.episodeIDs.contains(where: library.missingHomeItems.contains)
        if needsRetry || selection.episodeIDs.contains(where: { library.homeItems[$0] == nil }) {
            let status = Group {
                if needsRetry {
                    Button("Retry Loading Episodes") { Task { await library.loadHomeItems(history: player.history) } }
                } else { ProgressView() }
            }
            if inShelf {
                // Match a loaded card so resolving a selection cannot move the links below it.
                VStack(spacing: 5) {
                    status.frame(width: cardWidth, height: cardWidth)
                    episodeTitle(" ", reservesSpace: true).hidden()
                }
            } else {
                status.padding(.horizontal)
            }
        }
    }

    private func episodeTitle(_ title: String, reservesSpace: Bool) -> some View {
        Text(title).font(.subheadline.weight(.semibold))
            .lineLimit(2, reservesSpace: reservesSpace)
            .multilineTextAlignment(.leading)
    }

    @ViewBuilder private func episodeShelf(_ section: HomeSection, selection: StudioHome.Selection? = nil) -> some View {
        let episodes = rows(for: section)
        let total = selection?.episodeIDs.count ?? episodes.count
        if total > 0 {
            shelf(section, count: total) {
                rail {
                    ForEach(episodes) { episode in
                        let artwork = episode.artwork ?? library.show(for: episode)?.artwork
                            ?? player.currentShow.flatMap { $0.id == episode.showID ? $0.artwork : nil }
                        VStack(alignment: .leading, spacing: 5) {
                            ZStack(alignment: .bottomTrailing) {
                                Button { details(episode, episodes) } label: {
                                    Cover(artwork: artwork, radius: 10)
                                }.accessibilityLabel(episode.name)
                                if section == .listening {
                                    Button {
                                        player.toggle(episode, from: .home, following: player.candidates(after: episode, from: .home, in: episodes))
                                    } label: {
                                        Image(systemName: player.current?.id == episode.id && player.playing ? "pause.circle.fill" : "play.circle.fill")
                                            .font(.title).symbolRenderingMode(.palette).foregroundStyle(.white, .purple)
                                            .frame(width: 44, height: 44)
                                    }.accessibilityLabel(player.current?.id == episode.id && player.playing ? Text("Pause") : Text("Play"))
                                }
                            }
                            if section == .listening, episode.duration > 0 {
                                ProgressView(value: min(player.playbackPosition(for: episode) / episode.duration, 1))
                                    .tint(.purple)
                            }
                            Button { details(episode, episodes) } label: {
                                episodeTitle(episode.name, reservesSpace: selection != nil)
                            }
                        }.frame(width: cardWidth)
                    }
                    if let selection { itemStatus(selection, inShelf: true) }
                }
            }
        }
    }

    private func investigationTile(_ season: StudioHome.Investigation) -> some View {
        tile(season.title, artwork: season.artwork) { navigate(.homeSection(.investigation(season.id))) }
    }

    private func tile(_ title: String, artwork: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Cover(artwork: artwork, radius: 10)
                Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading).lineLimit(2)
            }
        }.buttonStyle(.plain)
    }

    private var cardWidth: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? 158 : 145 }

    private func rail<Cards: View>(@ViewBuilder cards: () -> Cards) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                cards()
            }.padding(.horizontal)
        }.scrollIndicators(.hidden).buttonStyle(.plain)
    }

    private func shelf<Content: View>(_ section: HomeSection, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(section, count: count)
            content()
        }
    }

    private func header(_ section: HomeSection, count: Int) -> some View {
        let title = section.title(in: home)
        return Button { navigate(.homeSection(section)) } label: {
            HStack(spacing: 8) {
                if section == .allShows { Image(systemName: "square.grid.2x2").foregroundStyle(.tint) }
                CountedHeading(title: title, count: count)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal)
            .accessibilityLabel(Text(verbatim: "\(title), \(count)")).accessibilityAddTraits(.isHeader)
    }
}

struct CountBadge: View {
    let count: Int
    @ScaledMetric(relativeTo: .caption2) private var digitSize = 11.0

    static func height(_ digitSize: CGFloat) -> CGFloat { ceil(digitSize * 16 / 11) }
    static func horizontalPadding(_ digitSize: CGFloat) -> CGFloat { digitSize * 0.36 }
    static func cornerRadius(_ height: CGFloat) -> CGFloat { height * 0.3 }

    var body: some View {
        let height = Self.height(digitSize)
        Text(verbatim: count.formatted(.number.locale(AppLocalization.locale)))
            .font(.system(size: digitSize, weight: .medium))
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .padding(.horizontal, Self.horizontalPadding(digitSize))
            .frame(minWidth: height, minHeight: height)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: Self.cornerRadius(height)))
            .fixedSize()
    }
}

// Keep the count and disclosure arrow together when a heading wraps.
private struct CountedHeading: UIViewRepresentable {
    let title: String
    let count: Int
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .caption2) private var digitSize = 11.0
    @ScaledMetric(relativeTo: .title3) private var titleSize = 20.0

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let font = UIFont.systemFont(ofSize: titleSize, weight: .bold)
        let number = NSAttributedString(string: count.formatted(.number.locale(AppLocalization.locale)), attributes: [
            .font: UIFont.systemFont(ofSize: digitSize, weight: .medium),
            .foregroundColor: UIColor.secondaryLabel.resolvedColor(with: traits)
        ])
        let size = number.size()
        let height = CountBadge.height(digitSize)
        let bounds = CGRect(x: 0, y: 0, width: max(height, ceil(size.width + 2 * CountBadge.horizontalPadding(digitSize))), height: height)
        let symbol = UIImage.SymbolConfiguration(pointSize: titleSize * 0.65, weight: .semibold)
        let arrow = UIImage(systemName: "chevron.forward", withConfiguration: symbol)?
            .withTintColor(label.tintColor.resolvedColor(with: traits), renderingMode: .alwaysOriginal)
        let gap: CGFloat = 5
        let rtl = label.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let attachmentWidth = bounds.width + (arrow.map { gap + $0.size.width } ?? 0)
        let attachmentSize = CGSize(width: attachmentWidth, height: max(height, arrow?.size.height ?? 0))
        let badgeBounds = bounds.offsetBy(dx: rtl ? attachmentWidth - bounds.width : 0,
                                          dy: (attachmentSize.height - height) / 2)
        let badge = NSTextAttachment()
        badge.image = UIGraphicsImageRenderer(size: attachmentSize).image { _ in
            UIColor.tertiarySystemFill.resolvedColor(with: traits).setFill()
            UIBezierPath(roundedRect: badgeBounds, cornerRadius: CountBadge.cornerRadius(height)).fill()
            number.draw(at: CGPoint(x: badgeBounds.midX - size.width / 2, y: badgeBounds.midY - size.height / 2))
            if let arrow {
                arrow.draw(at: CGPoint(x: rtl ? 0 : bounds.maxX + gap, y: (attachmentSize.height - arrow.size.height) / 2))
            }
        }
        badge.bounds = CGRect(origin: CGPoint(x: 0, y: (font.capHeight - attachmentSize.height) / 2), size: attachmentSize)
        let heading = NSMutableAttributedString(string: title + "\u{00a0}", attributes: [.font: font, .foregroundColor: UIColor.label])
        heading.append(NSAttributedString(attachment: badge))
        label.attributedText = heading
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: measured.height)
    }
}
