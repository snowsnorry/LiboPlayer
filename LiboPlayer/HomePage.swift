import SwiftUI
import UIKit

struct HomePage: View {
    @Environment(\.colorScheme) private var scheme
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
        VStack(alignment: .leading, spacing: 24) {
            episodeShelf(.listening)
            if let cards = library.premieres.cards {
                ForEach(cards) { card in premiere(card) }
                remainingShelves
            }
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder private var remainingShelves: some View {
        episodeShelf(.editors)
        if !home.investigations.isEmpty {
            shelf(.investigations, count: home.investigations.count) {
                rail { ForEach(home.investigations) { investigationTile($0, side: cardWidth) } }
            }
        }
        episodeShelf(.weekly)
        if !topShows.isEmpty {
            shelf(.top, count: topShows.count) {
                rail {
                    ForEach(topShows) { show in
                        Button { navigate(.show(show)) } label: {
                            tileLabel(show.name, artwork: show.artwork, side: cardWidth, count: show.episodeCount)
                        }
                        .accessibilityLabel(Text(verbatim: show.name))
                        .accessibilityValue(show.episodeCount.map { Text("Total episodes: \($0)") } ?? Text(verbatim: ""))
                        .padding(6)
                        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16))
                        .showContextMenu(for: show) { navigate(.show($0)) }
                        .padding(-6)
                    }
                }
            }
        }
        header(.allShows, count: library.shows.count).padding(.horizontal)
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
                itemStatus(selection)
            }
        }
        .listStyle(.plain)
        .modifier(EpisodeListAnimation(ids: episodes.map(\.id)))
    }

    private func row(_ episode: Episode, in rows: [Episode], layout: EpisodeListRow.Layout = .list) -> some View {
        let source = QueueSource.homeSection(section)
        return EpisodeListRow(episode: episode, source: source, rows: rows, layout: layout, openShow: { navigate(.show($0)) }) {
            navigate(.episode(episode, source, context: .orderedResults(rows.map(\.offlineMetadata))))
        }
    }

    @ViewBuilder private func itemStatus(_ selection: StudioHome.Selection) -> some View {
        if selection.episodeIDs.contains(where: library.missingHomeItems.contains) {
            Button("Retry Loading Episodes") { Task { await library.loadHomeItems(history: player.history) } }
                .padding(.horizontal)
        } else if selection.episodeIDs.contains(where: { library.homeItems[$0] == nil }) {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func premiere(_ card: PremiereBatch.Card) -> some View {
        let selection = card.selection
        let section = HomeSection.selection(selection.id)
        let episodes = rows(for: section)
        let background = card.tint?.premiereBackground(for: scheme) ?? Color(uiColor: .secondarySystemBackground)
        return VStack(alignment: .leading, spacing: 10) {
            header(section, count: episodes.count, card: card)
            ForEach(episodes) { episode in
                Divider()
                row(episode, in: episodes, layout: .premiere)
            }
        }
        .padding(16)
        .background(background, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal)
    }

    @ViewBuilder private func episodeShelf(_ section: HomeSection) -> some View {
        let episodes = rows(for: section)
        if !episodes.isEmpty {
            shelf(section, count: episodes.count) {
                EpisodeCarousel(weekly: section == .weekly, episodes: episodes) { episode in
                    row(episode, in: episodes, layout: section == .weekly ? .weekly : .carousel)
                }
            }
        }
    }

    private func investigationTile(_ season: StudioHome.Investigation, side: CGFloat? = nil) -> some View {
        Button { navigate(.homeSection(.investigation(season.id))) } label: {
            tileLabel(season.title, artwork: season.artwork, side: side)
        }.buttonStyle(.plain)
    }

    private func tileLabel(_ title: String, artwork: String?, side: CGFloat?, count: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Cover(artwork: artwork, radius: 10)
                .frame(width: side, height: side)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .bottomTrailing) {
                    if let count { EpisodeCountBadge(count: count).padding(6) }
                }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.leading)
                .lineLimit(2, reservesSpace: side != nil)
        }
        .frame(width: side, alignment: .leading)
    }

    private var cardWidth: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? 158 : 145 }

    private func rail<Cards: View>(@ViewBuilder cards: () -> Cards) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                cards()
            }.padding(.horizontal)
        }
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .buttonStyle(.plain)
    }

    private func shelf<Content: View>(_ section: HomeSection, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(section, count: count).padding(.horizontal)
            content()
        }
    }

    private func header(_ section: HomeSection, count: Int, card: PremiereBatch.Card? = nil) -> some View {
        let title = section.title(in: home)
        return Button {
            if let show = card?.selection.commonShow(in: library.homeItems, resolve: library.show(for:)) {
                navigate(.show(show))
            } else {
                navigate(.homeSection(section))
            }
        } label: {
            HStack(spacing: 8) {
                if let card {
                    if let image = card.image {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 76, height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .accessibilityHidden(true)
                    } else {
                        Cover(artwork: nil, radius: 8).frame(width: 76)
                    }
                }
                if section == .allShows { Image(systemName: "square.grid.2x2").foregroundStyle(.tint) }
                CountedHeading(title: title, count: count)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(title), \(count)")).accessibilityAddTraits(.isHeader)
    }
}

private struct EpisodeCarousel<Card: View>: View {
    let weekly: Bool
    let episodes: [Episode]
    @ViewBuilder let card: (Episode) -> Card

    private var limit: ViewAlignedScrollTargetBehavior.LimitBehavior {
        if #available(iOS 18, *) { return .alwaysByOne }
        return .always
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(episodes) { episode in
                        card(episode)
                            .containerRelativeFrame(.horizontal) { width, _ in
                                cardWidth(available: width)
                            }
                    }
                }
                .scrollTargetLayout()
                // Allow the last page to snap to the same leading inset as the first.
                Color.clear.frame(height: 1)
                    .containerRelativeFrame(.horizontal) { width, _ in
                        let stride = cardWidth(available: width) + 12
                        guard CGFloat(episodes.count) * stride > width + 12 else { return 0 }
                        return (width + 12).truncatingRemainder(dividingBy: stride)
                    }
            }
        }
        .safeAreaPadding(.horizontal, 16)
        .scrollClipDisabled()
        .scrollTargetBehavior(.viewAligned(limitBehavior: limit))
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func cardWidth(available: CGFloat) -> CGFloat {
        if weekly { return min(300, (available + 32) * 0.62) }
        if episodes.count == 1 { return available }
        let columns = min(episodes.count, max(1, Int((available + 12) / 340)))
        // The next cover starts 32 points before the screen edge, including the 16-point margin.
        let preview: CGFloat = episodes.count > columns ? 28 : 0
        return max(0, (available - preview - 12 * CGFloat(columns - 1)) / CGFloat(columns))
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

private struct EpisodeCountBadge: View {
    let count: Int

    private var label: some View {
        HStack(spacing: 3) {
            Image(systemName: "square.stack.3d.up.fill")
            Text(verbatim: String(count)).monospacedDigit()
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .accessibilityHidden(true)
    }

    var body: some View {
        if #available(iOS 26, *) {
            label.glassEffect(.regular.tint(.black.opacity(0.35)), in: Capsule())
                .environment(\.colorScheme, .dark)
        } else {
            label.background(.thinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
        }
    }
}
