import SwiftUI
import UIKit

struct EpisodeDetails: View {
    @Environment(PodcastLibrary.self) private var library
    let episode: Episode
    let source: QueueSource
    let context: EpisodeListContext?
    let openAccount: (EpisodeAccountRequest) -> Void
    let openShow: (Show) -> Void
    @State private var summary: AttributedString?
    @State private var loadingDescription = false
    @State private var returningToComments = false

    var body: some View {
        let episode = library.currentEpisode(self.episode)
        let show = library.show(for: episode)
        ScrollViewReader { scroll in
            ScrollView {
                content(episode, show: show, scroll: scroll)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .screenTitle(Text("Episode"), besideBackButtonOnPad: true)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    EpisodeMenuActions(episode: episode, openDetails: nil, openShow: openShow)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .task(id: ObjectIdentifier(library.session)) { await loadDescription() }
    }

    private func content(_ episode: Episode, show: Show?, scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Cover(artwork: episode.artwork ?? show?.artwork, radius: 14)
                .frame(width: 168)
            VStack(alignment: .leading, spacing: 6) {
                if let show { Text(show.name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary) }
                Text(episode.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if episode.published > 0 {
                    Text(Date(timeIntervalSince1970: episode.published), format: .dateTime.day().month(.wide).year())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            EpisodeDetailActions(episode: episode, source: source, context: context) {
                openAccount(.playback(episode))
            }
            if let summary {
                Divider()
                EpisodeSummary(summary: summary)
            } else if loadingDescription {
                ProgressView("Loading description…").font(.subheadline)
            }
            Divider()
            EpisodeComments(episodeID: episode.id, scroll: scroll, returningAfterLogin: $returningToComments) {
                openAccount(.comments { returningToComments = true })
            }
            .id(library.account)
            .id(episode.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private func loadDescription() async {
        let archived = library.episodes[episode.showID]?.first { $0.id == episode.id }
        if let description = episode.description ?? archived?.description,
           let text = StudioDescription.readableText(description) {
            summary = text
            return
        }

        loadingDescription = true
        defer { loadingDescription = false }
        let owner = library.account
        guard let session = try? await library.sessionForRequest(), !Task.isCancelled,
              owner == library.account,
              let description = try? await session.episodeDescription(episode.id),
              !Task.isCancelled, session === library.session else { return }
        summary = StudioDescription.readableText(description)
    }

}

private struct EpisodeSummary: View {
    let summary: AttributedString
    @State private var expanded = false
    private static let toggle = URL(string: "liboplayer:toggle-description")!

    private var displayed: AttributedString {
        guard let end = summary.characters.firstIndex(where: \.isNewline) else { return summary }
        var text = expanded ? summary : AttributedString(summary[..<end])
        var link = AttributedString(expanded ? AppLocalization.string("Show less") : AppLocalization.string("More"))
        link.link = Self.toggle
        text.append(AttributedString(" "))
        text.append(link)
        return text
    }

    var body: some View {
        Text(displayed)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                guard url == Self.toggle else { return .systemAction }
                expanded.toggle()
                return .handled
            })
    }
}

private struct EpisodeDetailActions: View {
    @Environment(PodcastPlayer.self) private var player
    @Environment(PodcastLibrary.self) private var library
    @ScaledMetric(relativeTo: .headline) private var buttonHeight: CGFloat = 48
    let episode: Episode
    let source: QueueSource
    let context: EpisodeListContext?
    let openAccount: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    primaryAction.fixedSize()
                    if episode.locked { Spacer(minLength: 0) }
                    collectionButtons
                }
                VStack(alignment: .leading, spacing: 10) {
                    primaryAction
                    collectionButtons
                }
            }
            if episode.locked { accountButton }
            if player.isFinished(episode) {
                Label {
                    Text(LocalizedStringResource("episode.status.played", defaultValue: "Played"))
                } icon: {
                    Image(systemName: "checkmark")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    private var accessLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").foregroundStyle(.secondary)
            if episode.duration.isFinite, episode.duration > 0 {
                Text(Duration.seconds(ceil(episode.duration / 60) * 60),
                     format: .units(allowed: [.hours, .minutes], width: .narrow))
                Text("·").accessibilityHidden(true)
            }
            Text(episode.access == .guide ? "Audioguide access required" : "With a Libo/Libo+ subscription")
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private var accountButton: some View {
        Button(action: openAccount) {
            HStack(spacing: 5) {
                if !library.isSignedIn || library.needsReauthentication {
                    if episode.access != .guide {
                        Text("Already subscribed?").foregroundStyle(.primary)
                    }
                    Text("Sign in").fontWeight(.semibold).foregroundStyle(.tint)
                } else {
                    Text(episode.access == .guide ? "Account" : "Manage subscription")
                        .fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var primaryAction: some View {
        if episode.locked {
            accessLabel
        } else {
            EpisodePlaybackButton(episode: episode, source: source, following: {
                player.catalogContinuation(after: episode, from: source, context: context)
            }, prominentHeight: max(44, buttonHeight))
        }
    }

    private var collectionButtons: some View {
        HStack(spacing: 10) {
            EpisodeSaveButton(episode: episode)
            EpisodeDownloadButton(episode: episode)
        }
        .buttonStyle(.plain)
        .labelStyle(EpisodeActionIcon(diameter: max(44, buttonHeight)))
    }
}

private struct EpisodeActionIcon: LabelStyle {
    let diameter: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration)
            .labelStyle(.iconOnly)
            .font(.title3.weight(.semibold))
            .foregroundStyle(.tint)
            .frame(width: diameter, height: diameter)
            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            .contentShape(Circle())
    }
}
