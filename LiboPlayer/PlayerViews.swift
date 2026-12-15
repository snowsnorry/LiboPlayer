import SwiftUI
import AVKit

@available(iOS 26.0, *)
struct MiniPlayerAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayer(inline: placement == .inline)
    }
}

struct MiniPlayer: View {
    @Environment(PodcastPlayer.self) private var player
    let inline: Bool

    var body: some View {
        if let item = player.current {
            let show = player.currentShow
            HStack(spacing: inline ? 0 : 4) {
                Button { player.expanded = true } label: {
                    HStack(spacing: 8) {
                        Cover(artwork: item.artwork ?? show?.artwork, radius: 6)
                            .frame(width: inline ? 28 : 32, height: inline ? 28 : 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            if let show {
                                Text(show.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Open player")
                Button { player.toggle() } label: {
                    Image(systemName: player.canPause ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel(player.canPause ? Text("Pause") : Text("Play"))
                    .disabled(player.loading)
                if !inline {
                    Button { player.seek(player.position + 30) } label: {
                        Image(systemName: "goforward.30").frame(width: 44, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel("Skip forward 30 seconds")
                        .disabled(player.loading)
                }
            }
            .padding(.leading, inline ? 8 : 16)
            .padding(.trailing, inline ? 2 : 8)
        } else if let first = player.queue.manual.first {
            HStack {
                Button { player.expanded = true } label: {
                    Label(first.name, systemImage: "list.bullet").lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                Button { player.play(first, in: .manual) } label: {
                    Image(systemName: "play.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("Play")
            }.buttonStyle(.plain).padding(.horizontal, 12)
        }
    }
}

struct PlayerSheet: View {
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var dragging: Double?
    @State private var showingQueue = false
    let navigate: (LibraryRoute) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            contents
            ScrollView { contents.frame(minHeight: 420) }
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
        .onAppear { if player.current == nil { showingQueue = true } }
        .onChange(of: player.current?.id) { dragging = nil }
    }

    private var contents: some View {
        VStack(spacing: 12) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
                    .accessibilityLabel("Minimize player")
                Spacer()
                if let item = player.current {
                    PlayerEpisodeMenu(episode: item, navigate: navigate)
                }
            }
            if showingQueue || player.current == nil {
                if let item = player.current {
                    HStack(spacing: 12) {
                        Cover(artwork: item.artwork ?? player.currentShow?.artwork, radius: 8)
                            .frame(width: 56, height: 56)
                        titles(item).lineLimit(2)
                    }
                }
                PlayerQueueList().frame(minHeight: 88, maxHeight: .infinity)
            } else if let item = player.current {
                Cover(artwork: item.artwork ?? player.currentShow?.artwork, radius: 18)
                    .frame(maxHeight: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
                titles(item)
            }
            timeline
            controls
        }
        .foregroundStyle(.primary)
    }

    private func titles(_ item: Episode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if item.published > 0 {
                Text(Date(timeIntervalSince1970: item.published), format: .dateTime.day().month(.wide).year())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(item.name).font(showingQueue ? .headline : .title2.bold())
            if let show = player.currentShow { Text(show.name).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timeline: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(get: { min(dragging ?? player.position, max(1, player.duration)) },
                                  set: { dragging = $0 }), in: 0...max(1, player.duration)) { editing in
                if !editing, let target = dragging { player.seek(target); dragging = nil }
            }.disabled(player.current == nil || player.loading || player.duration <= 0)
            .accessibilityLabel("Playback position")
            HStack {
                Text(clock(dragging ?? player.position))
                    .foregroundStyle(.secondary)
                Spacer()
                let remaining = max(0, player.duration - (dragging ?? player.position))
                switch player.sleepTimer {
                case .off:
                    Text("−" + clock(remaining)).foregroundStyle(.secondary)
                case .endOfEpisode:
                    sleepCountdown(remaining)
                case .interval(_, let deadline):
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let time = ContinuousClock.now.duration(to: deadline).components
                        sleepCountdown(Double(time.seconds + (time.attoseconds > 0 ? 1 : 0)))
                    }
                }
            }.font(.caption.monospacedDigit())
        }
    }

    private func sleepCountdown(_ seconds: Double) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "zzz")
            Text(clock(seconds))
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(Text(Duration.seconds(Int(max(0, seconds))), format: .units(allowed: [.hours, .minutes, .seconds], width: .wide)))
    }

    private var controls: some View {
        let transportDisabled = player.current == nil || player.loading
        return Grid(horizontalSpacing: 0, verticalSpacing: 12) {
            GridRow {
                PlaybackSpeedMenu()
                    .foregroundStyle(player.speed == 1 ? Color.secondary : Color.primary)
                Button { player.seek(player.position - 15) } label: {
                    Image(systemName: "gobackward.15").font(.title).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Skip back 15 seconds")
                .disabled(transportDisabled)
                Button { player.toggle() } label: {
                    Group {
                        if player.loading {
                            ProgressView().accessibilityLabel("Loading audio…")
                        } else if player.canPause {
                            Label("Pause", systemImage: "pause.fill")
                        } else if player.isAtEnd {
                            Label("Replay", systemImage: "arrow.clockwise")
                        } else {
                            Label("Play", systemImage: "play.fill")
                        }
                    }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 44))
                    .frame(width: 52, height: 58)
                }
                .disabled(transportDisabled)
                Button { player.seek(player.position + 30) } label: {
                    Image(systemName: "goforward.30").font(.title).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Skip forward 30 seconds")
                .disabled(transportDisabled)
                SleepTimerMenu()
                    .disabled(player.current == nil)
            }
            .frame(maxWidth: .infinity)

            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                AudioRoutePicker().frame(width: 52, height: 44)
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Button { showingQueue.toggle() } label: {
                    Image(systemName: showingQueue ? "list.bullet.circle.fill" : "list.bullet")
                        .font(.title2).frame(width: 52, height: 44)
                }
                .accessibilityLabel("Queue")
                .accessibilityAddTraits(showingQueue ? .isSelected : [])
                .disabled(player.current == nil)
            }
        }
        .frame(maxWidth: 390)
        .padding(.horizontal, -12)
    }

    private func clock(_ seconds: Double) -> String {
        Duration.seconds(Int(max(0, seconds))).formatted(.time(pattern: .minuteSecond).locale(AppLocalization.locale))
    }
}

private struct SleepTimerMenu: View {
    @Environment(PodcastPlayer.self) private var player

    private var selectedMinutes: Int? {
        if case let .interval(minutes, _) = player.sleepTimer { return minutes }
        return nil
    }

    private func intervalTitle(_ minutes: Int) -> Text {
        Text(Duration.seconds(minutes * 60), format: .units(allowed: [.hours, .minutes], width: .wide))
    }

    private var selection: Text {
        if let selectedMinutes { return intervalTitle(selectedMinutes) }
        return player.sleepTimer == .off ? Text("Off") : Text("When episode ends")
    }

    var body: some View {
        let active = player.sleepTimer != .off
        Menu {
            Toggle("When episode ends", isOn: Binding(
                get: { player.sleepTimer == .endOfEpisode },
                set: { _ in player.setSleepTimer(.endOfEpisode) }
            ))
            ForEach([60, 45, 30, 15, 10, 5], id: \.self) { minutes in
                // Selecting the checked interval again restarts it from now.
                Toggle(isOn: Binding(get: { selectedMinutes == minutes }, set: { _ in
                    let deadline = ContinuousClock.now.advanced(by: .seconds(minutes * 60))
                    player.setSleepTimer(.interval(minutes: minutes, deadline: deadline))
                })) {
                    intervalTitle(minutes)
                }
            }
            Toggle("Off", isOn: Binding(
                get: { player.sleepTimer == .off },
                set: { _ in player.setSleepTimer(.off) }
            ))
        } label: {
            Image(systemName: "moon.zzz.fill")
                .font(.title3)
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .shadow(color: .primary.opacity(active ? 0.35 : 0), radius: 3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(selection)
    }
}

private struct PlaybackSpeedMenu: View {
    @Environment(PodcastPlayer.self) private var player

    var body: some View {
        Menu {
            Picker("Playback speed", selection: Binding(get: { player.speed }, set: player.setSpeed)) {
                ForEach([Float(0.75), 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in
                    Text(verbatim: "\(rate.formatted(.number.locale(AppLocalization.locale)))×").tag(rate)
                }
            }
        } label: {
            Text(verbatim: "\(player.speed.formatted(.number.locale(AppLocalization.locale)))×").font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Playback speed")
        .accessibilityValue(Text(verbatim: "\(player.speed.formatted(.number.locale(AppLocalization.locale)))×"))
    }
}

struct PadMiniPlayer: View {
    @Environment(PodcastPlayer.self) private var player
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    let episode: Episode
    let navigate: (LibraryRoute) -> Void

    var body: some View {
        let narrow = sizeClass == .compact || typeSize.isAccessibilitySize
        let shape = RoundedRectangle(cornerRadius: narrow ? 24 : 36, style: .continuous)
        let bar = Group {
            if narrow {
                VStack(spacing: 0) {
                    HStack {
                        nowPlaying
                        PlayerEpisodeMenu(episode: episode, navigate: navigate)
                    }
                    transport
                }
            } else {
                HStack(spacing: 14) {
                    transport
                    nowPlaying
                    PlayerEpisodeMenu(episode: episode, navigate: navigate)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        Group {
            if #available(iOS 26, *) {
                bar.glassEffect(.regular, in: shape)
            } else {
                bar.background(.regularMaterial, in: shape)
            }
        }
        .frame(maxWidth: 1000)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    private var transport: some View {
        HStack(spacing: 4) {
            PlaybackSpeedMenu()
            Button { player.seek(player.position - 15) } label: {
                Image(systemName: "gobackward.15").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Skip back 15 seconds")
            Button { player.toggle() } label: {
                Group {
                    if player.loading { ProgressView() }
                    else { Image(systemName: player.canPause ? "pause.fill" : "play.fill").font(.title) }
                }.frame(width: 44, height: 44)
            }
            .accessibilityLabel(player.canPause ? Text("Pause") : Text("Play"))
            Button { player.seek(player.position + 30) } label: {
                Image(systemName: "goforward.30").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Skip forward 30 seconds")
        }
        .font(.title2)
        .disabled(player.loading)
    }

    private var nowPlaying: some View {
        let show = player.currentShow
        return Button { player.expanded = true } label: {
            HStack(spacing: 10) {
                Cover(artwork: episode.artwork ?? show?.artwork, radius: 6).frame(width: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(episode.name).font(.headline).lineLimit(1)
                    if let show { Text(show.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .accessibilityHint("Open player")
    }
}

private struct PlayerEpisodeMenu: View {
    @Environment(PodcastPlayer.self) private var player
    let episode: Episode
    let navigate: (LibraryRoute) -> Void

    var body: some View {
        Menu {
            EpisodeMenuActions(episode: episode, openDetails: {
                navigate(.episode(episode, player.source))
            }, openShow: { navigate(.show($0)) })
        } label: {
            Image(systemName: "ellipsis").font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("More")
        .accessibilityValue(Text(verbatim: episode.name))
    }
}

private struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView { AVRoutePickerView() }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.tintColor = .label
        view.activeTintColor = .systemPurple
    }
}
