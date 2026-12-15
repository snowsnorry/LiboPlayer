import SwiftUI
import WatchKit

struct WatchPlayer: View {
    @Environment(PodcastPlayer.self) private var player
    @Environment(PodcastLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    private enum Destination: Hashable { case options, queue }
    @State private var path: [Destination] = []

    private var volumeFocused: Bool {
        scenePhase == .active && path.isEmpty && player.current != nil
            && player.message == nil && library.message == nil
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let episode = player.current {
                    face(episode)
                } else {
                    WatchQueue { path.removeAll() }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close", systemImage: "xmark") { player.expanded = false }
                            }
                        }
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .options:
                    if let episode = player.current {
                        WatchPlaybackOptions(episode: episode) { path.append(.queue) }
                    }
                case .queue:
                    WatchQueue { path.removeAll() }
                }
            }
        }
        .modifier(WatchVolumeOverlay(active: volumeFocused))
    }

    private func face(_ episode: Episode) -> some View {
        let art = WatchArtwork.address(episode.artwork, library.show(for: episode)?.artwork)
        return WatchPlaybackFace(episode: episode, art: art)
            .background { backdrop(art).ignoresSafeArea() }
            .background {
                // Keep the system control in the focus hierarchy, behind the opaque artwork backdrop.
                LocalVolumeControl(focused: volumeFocused)
                    .frame(width: 32, height: 32)
                    .accessibilityLabel("Volume")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { player.expanded = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("More", systemImage: "ellipsis") { path.append(.options) }
                }
            }
    }

    private func backdrop(_ art: String?) -> some View {
        GeometryReader { space in
            ZStack {
                Color(white: 0.22)
                WatchArtworkImage(address: art) { Color.clear }
                    .frame(width: space.size.width, height: space.size.height)
                    .clipped()
                    .blur(radius: 24)
                LinearGradient(colors: [.black.opacity(0.28), .black.opacity(0.52)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipped()
        }
        .accessibilityHidden(true)
    }
}

private struct WatchPlaybackFace: View {
    let episode: Episode
    let art: String?
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { face in
            let playSize = min(54, max(42, face.size.width * 0.24))
            VStack(spacing: 4) {
                GeometryReader { space in
                    let side = min(space.size.width * 0.5, space.size.height)
                    WatchArt(address: art, size: side)
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                VStack(spacing: 1) {
                    Text(episode.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .multilineTextAlignment(.center)
                    Text("\(Duration.seconds(max(0, player.duration - player.position)).formatted(.time(pattern: .minuteSecond).locale(AppLocalization.locale))) left")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 0) {
                    transport("Skip back 15 seconds", "gobackward.15", size: playSize * 0.76) {
                        player.seek(player.position - 15)
                    }
                    if player.loading {
                        ProgressView()
                            .frame(width: playSize, height: playSize)
                            .modifier(TransportCircle(primary: true))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        transport(player.playing ? "Pause" : "Play", player.playing ? "pause.fill" : "play.fill",
                                  size: playSize, primary: true) { player.toggle() }
                    }
                    transport("Skip forward 30 seconds", "goforward.30", size: playSize * 0.76) {
                        player.seek(player.position + 30)
                    }
                }
                .frame(height: max(44, playSize))
                .disabled(player.loading)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The square cover fits between the toolbar buttons, just below the clock.
            .padding(.top, face.size.height * 0.19)
            .padding(.bottom, face.size.height * 0.045)
        }
        .ignoresSafeArea(.container, edges: .vertical)
    }

    private func transport(_ name: LocalizedStringKey, _ icon: String, size: CGFloat,
                           primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * (primary ? 0.45 : 0.60), weight: .semibold))
                .frame(width: size, height: size)
                .modifier(TransportCircle(primary: primary))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

private struct TransportCircle: ViewModifier {
    let primary: Bool

    func body(content: Content) -> some View {
        content
            .background(.white.opacity(primary ? 0.22 : 0.11), in: Circle())
            .overlay {
                Circle().strokeBorder(.white.opacity(primary ? 0.62 : 0.30), lineWidth: primary ? 1.4 : 0.7)
            }
    }
}

private struct WatchPlaybackOptions: View {
    let episode: Episode
    let openQueue: () -> Void
    @Environment(PodcastPlayer.self) private var player
    @State private var outputs = false

    var body: some View {
        List {
            Button(action: openQueue) {
                HStack {
                    Label("Queue", systemImage: "list.bullet")
                    if !player.queue.manual.isEmpty {
                        Spacer()
                        Text(player.queue.manual.count, format: .number)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.white.opacity(0.13), in: Capsule())
                    }
                }
            }
            Picker("Speed", selection: Binding(get: { player.speed }, set: player.setSpeed)) {
                ForEach([0.75, 1, 1.25, 1.5, 1.75, 2] as [Float], id: \.self) { value in
                    Text("\(value.formatted(.number.locale(AppLocalization.locale)))×").tag(value)
                }
            }
            NavigationLink {
                WatchPositionEditor()
            } label: { Label("Position", systemImage: "clock") }
            .disabled(player.duration <= 0 || player.loading)
            Button("Audio Output", systemImage: "airplayaudio") { outputs = true }
            NavigationLink {
                WatchEpisodeActions(episode: episode)
            } label: { Label("Episode actions", systemImage: "ellipsis") }
        }
        .navigationTitle("More")
        .sheet(isPresented: $outputs) { NowPlayingView() }
    }
}

private struct WatchPositionEditor: View {
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var position: Double = 0

    var body: some View {
        VStack {
            Text(Duration.seconds(position), format: .time(pattern: .minuteSecond)).monospacedDigit()
            Slider(value: $position, in: 0...max(1, player.duration))
                .accessibilityLabel("Playback position")
            Button("Done") {
                player.seek(position)
                dismiss()
            }
        }
        .padding(.horizontal)
        .navigationTitle("Position")
        .onAppear { position = player.position }
    }
}

private struct WatchQueue: View {
    @Environment(PodcastPlayer.self) private var player
    @Environment(PodcastLibrary.self) private var library
    let didSelect: () -> Void

    var body: some View {
        let manual = player.queue.manual
        let upcoming = player.queue.upcoming
        List {
            if !manual.isEmpty {
                Section("Added Manually") { rows(manual, in: .manual) }
            }
            if !upcoming.isEmpty {
                Section("Coming Up") { rows(upcoming, in: .upcoming) }
            }
        }
        .navigationTitle("Queue")
        .overlay {
            if manual.isEmpty && upcoming.isEmpty {
                Text("Your Queue is Empty").foregroundStyle(.secondary)
            }
        }
        .modifier(EpisodeListAnimation(ids: [manual.map(\.id), upcoming.map(\.id)]))
    }

    private func rows(_ episodes: [Episode], in section: PlaybackQueueSection) -> some View {
        ForEach(episodes) { episode in
            Button {
                player.play(episode, in: section)
                if player.current?.id == episode.id { didSelect() }
            } label: {
                HStack(alignment: .top, spacing: WatchEpisodeRow.artworkSpacing) {
                    WatchArt(address: WatchArtwork.address(episode.artwork, library.show(for: episode)?.artwork),
                             size: WatchEpisodeRow.artworkSize)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(episode.name).episodeTitle().lineLimit(2)
                        if library.unavailableIDs.contains(episode.id) {
                            Text("Unavailable")
                        } else if !library.hasAccess(to: episode) {
                            Label("Subscription required", systemImage: "lock.fill")
                        } else if episode.duration > 0 {
                            let remaining = max(0, episode.duration - player.playbackPosition(for: episode))
                            Text(Duration.seconds(remaining), format: .units(allowed: [.hours, .minutes], width: .narrow))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .swipeActions {
                Button("Remove from Queue", systemImage: "text.badge.xmark", role: .destructive) {
                    player.remove(episode, from: section)
                }
            }
        }
    }
}
