import SwiftUI
import WatchKit

struct EpisodeTitleStyle: ViewModifier {
    @ScaledMetric(relativeTo: .body) var size: CGFloat = 14
    func body(content: Content) -> some View { content.font(.system(size: size, weight: .regular)) }
}

extension View {
    func episodeTitle() -> some View {
        modifier(EpisodeTitleStyle())
    }
}

struct WatchEpisodeRows: View {
    let episodes: [Episode]
    let source: QueueSource
    var body: some View {
        ForEach(episodes) { episode in WatchEpisodeRow(episode: episode, source: source, rows: episodes) }
            .modifier(EpisodeListAnimation(ids: episodes.map(\.id)))
    }
}

struct WatchEpisodeRow: View {
    static let artworkSize: CGFloat = 32
    static let artworkSpacing: CGFloat = 7

    let episode: Episode
    let source: QueueSource
    var rows: [Episode] = []
    var fallbackShow: Show?
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Environment(CloudNotifications.self) private var notifications
    @Environment(WatchDownloads.self) private var downloads
    @Environment(WatchNavigation.self) private var navigation
    private func openMenu() { navigation.path.append(.actions(episode)) }

    var body: some View {
        let show = library.show(for: episode) ?? fallbackShow
        Button {
            if episode.locked || library.unavailableIDs.contains(episode.id) { openMenu() }
            else {
                notifications.remotePlayer = .inactive
                if player.current?.id != episode.id || !player.playing {
                    let following = player.candidates(after: episode, from: source, in: rows)
                    player.toggle(episode, from: source, following: following)
                }
                player.expanded = true
            }
        } label: {
            HStack(alignment: .top, spacing: Self.artworkSpacing) {
                WatchArt(address: WatchArtwork.address(episode.artwork, show?.artwork), size: Self.artworkSize)
                VStack(alignment: .leading, spacing: 3) {
                    if let show, source != .downloaded { Text(show.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    Text(episode.name).episodeTitle().lineLimit(2)
                    HStack(spacing: 4) {
                        status
                        if library.isSaved(episode.id) { Image(systemName: "bookmark.fill").accessibilityLabel(Text(LocalizedStringResource("episode.status.saved", defaultValue: "Saved"))) }
                        if player.isFinished(episode) { Image(systemName: "checkmark").accessibilityLabel(Text(LocalizedStringResource("episode.status.played", defaultValue: "Played"))) }
                    }.font(.caption2).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("watch-episode")
        .accessibilityAction(named: "More") { openMenu() }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("More", systemImage: "ellipsis") { openMenu() }.tint(.purple)
        }
    }

    @ViewBuilder private var status: some View {
        if library.unavailableIDs.contains(episode.id) { Text("Unavailable") }
        else if episode.locked { Label("Subscription required", systemImage: "lock.fill") }
        else if source == .downloaded, library.collection.localURL(episode.id) != nil {
            Label("On Watch", systemImage: "checkmark.circle.fill").foregroundStyle(.purple)
        } else if let request = downloads.requests.first(where: { $0.id == episode.id }) {
            if let failure = request.failure { Text(failure.label) }
            else if request.waitingForNetwork == true { Text("Waiting for network") }
            else if let fraction = library.collection.downloadsInProgress[episode.id]?.fractionCompleted {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
            } else { Text("Downloading…") }
        } else {
            Image(systemName: player.current?.id == episode.id && player.playing ? "waveform" : "play.fill")
            let after = player.playbackPosition(for: episode)
            if episode.duration > 0 {
                Text(Duration.seconds(max(0, episode.duration - after)), format: .units(allowed: [.hours, .minutes], width: .narrow))
            }
            if library.collection.localURL(episode.id) != nil { Image(systemName: "arrow.down.circle.fill").accessibilityLabel(Text(LocalizedStringResource("episode.status.downloaded", defaultValue: "Downloaded"))) }
        }
    }
}

struct WatchEpisodeActions: View {
    let episode: Episode
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Environment(WatchDownloads.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemoval = false

    private func enqueue(first: Bool) {
        player.enqueue(episode, first: first)
        WKInterfaceDevice.current().play(.click)
        dismiss()
    }

    var body: some View {
        List {
            if player.current?.id != episode.id, library.hasAccess(to: episode),
               !library.unavailableIDs.contains(episode.id) {
                if player.queue.manual.first?.id != episode.id {
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                        enqueue(first: true)
                    }
                }
                if player.queue.manual.contains(where: { $0.id == episode.id }) {
                    Button("Remove from Queue", systemImage: "text.badge.xmark") {
                        player.remove(episode, from: .manual)
                        dismiss()
                    }
                } else if !player.queue.manual.isEmpty {
                    Button("Add to Queue", systemImage: "text.append") { enqueue(first: false) }
                }
            }
            let saved = library.isSaved(episode.id)
            let saveAction: LocalizedStringKey = saved ? "Unsave" : "Save"
            Button(saveAction, systemImage: saved ? "bookmark.slash" : "bookmark") {
                library.setSaved(!saved, for: episode); dismiss()
            }
            if library.hasAccess(to: episode) {
                if library.collection.localURL(episode.id) != nil {
                    Button("Remove Download", systemImage: "trash", role: .destructive) { confirmRemoval = true }
                } else if let request = downloads.requests.first(where: { $0.id == episode.id }) {
                    if !request.ready, !library.unavailableIDs.contains(episode.id) {
                        Button("Retry Download", systemImage: "arrow.clockwise") { downloads.enqueue(episode); dismiss() }
                    }
                    Button("Cancel Download", systemImage: "xmark.circle") { downloads.cancel(episode); dismiss() }
                } else if !library.unavailableIDs.contains(episode.id) {
                    Button("Download", systemImage: "arrow.down.circle") { downloads.enqueue(episode); dismiss() }
                }
            } else {
                Button("Download", image: .lockedDownload) {}
                    .tint(.gray)
                    .disabled(true)
                    .accessibilityValue(Text("Subscription required"))
            }
            let played = player.isFinished(episode)
            let playedAction: LocalizedStringKey = played ? "Mark as Unplayed" : "Mark as Played"
            Button(playedAction, systemImage: played ? "arrow.counterclockwise" : "checkmark.circle") {
                player.mark(episode, played: !played)
                dismiss()
            }
            NavigationLink { WatchEpisodeDetails(episode: episode) } label: { Label("Episode Details", systemImage: "info.circle") }
            if episode.locked { NavigationLink { WatchAccount() } label: { Label("Account", systemImage: "lock.fill") } }
        }
        .navigationTitle("Episode actions")
        .confirmationDialog("Remove the audio file from this Apple Watch?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove from Watch", role: .destructive) {
                do { try library.collection.removeDownload(episode.id); dismiss() }
                catch { library.message = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct WatchEpisodeDetails: View {
    let episode: Episode
    @Environment(PodcastLibrary.self) private var library
    @State private var summary: AttributedString?

    var body: some View {
        let show = library.show(for: episode)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack { WatchArt(address: WatchArtwork.address(episode.artwork, show?.artwork), size: 40); Text(show?.name ?? "").font(.caption) }
                Text(episode.name).episodeTitle()
                if episode.published > 0 { Text(Date(timeIntervalSince1970: episode.published), style: .date).font(.caption2) }
                if episode.locked { Label("Subscription required", systemImage: "lock.fill").font(.caption2) }
                if let summary { Text(summary).font(.footnote) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Episode")
        .task(id: episode.id) {
            var notes = episode.description
            if notes == nil { notes = try? await library.sessionForRequest().episodeDescription(episode.id) }
            guard !Task.isCancelled else { return }
            summary = notes.flatMap(StudioDescription.readableText)
        }
    }
}
