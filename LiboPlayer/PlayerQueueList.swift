import SwiftUI

struct PlayerQueueList: View {
    @Environment(PodcastPlayer.self) private var player
    @Environment(PodcastLibrary.self) private var library

    var body: some View {
        let manual = player.queue.manual
        let upcoming = player.queue.upcoming
        List {
            if !manual.isEmpty {
                Section {
                    rows(manual, in: .manual)
                } header: {
                    header {
                        HStack {
                            Text("Queue").font(.headline)
                            Spacer()
                            Button("Clear") { player.clearQueue() }
                        }
                    }
                }
            }
            if !upcoming.isEmpty {
                Section {
                    rows(upcoming, in: .upcoming)
                } header: {
                    header { Text("Coming Up").font(.headline) }
                }
            }
        }
        .listStyle(.plain)
        .modifier(EpisodeListAnimation(ids: [manual.map(\.id), upcoming.map(\.id)]))
        .textCase(nil)
        .overlay {
            if manual.isEmpty && upcoming.isEmpty {
                Text("Your Queue is Empty").foregroundStyle(.secondary)
            }
        }
    }

    private func header<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let surface = Color(uiColor: .systemBackground)
        return content()
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background {
                LinearGradient(stops: [
                    .init(color: surface, location: 0),
                    .init(color: surface, location: 0.35),
                    .init(color: surface.opacity(0), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .listRowInsets(EdgeInsets())
    }

    private func rows(_ episodes: [Episode], in section: PlaybackQueueSection) -> some View {
        ForEach(episodes) { episode in
            HStack {
                Button { player.play(episode, in: section) } label: {
                    HStack {
                        let show = library.show(for: episode)
                        Cover(artwork: episode.artwork ?? show?.artwork, radius: 5)
                            .frame(width: 46, height: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(episode.name).lineLimit(2)
                            HStack {
                                if let show { Text(show.name).lineLimit(1) }
                                if episode.duration > 0 {
                                    Text(Duration.seconds(episode.duration), format: .units(allowed: [.hours, .minutes], width: .narrow))
                                        .fixedSize()
                                }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(.rect)
                    .accessibilityHidden(true)
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .swipeActions {
                Button("Remove from Queue", systemImage: "text.badge.xmark", role: .destructive) {
                    player.remove(episode, from: section)
                }
                .labelStyle(.iconOnly).tint(.red)
            }
            .accessibilityActions {
                if let index = episodes.firstIndex(where: { $0.id == episode.id }) {
                    if index > 0 {
                        Button("Move Up") { player.move(episode, to: episodes[index - 1], in: section) }
                    }
                    if index + 1 < episodes.count {
                        Button("Move Down") { player.move(episode, to: episodes[index + 1], in: section) }
                    }
                }
            }
        }
        .onMove { indices, destination in
            var reordered = episodes
            reordered.move(fromOffsets: indices, toOffset: destination)
            player.reorder(reordered, in: section)
        }
    }
}
