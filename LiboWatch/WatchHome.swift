import SwiftUI
import WatchKit

enum WatchRoute: Hashable {
    case home, homeSection(HomeSection)
    case allShows, library, search, following, show(Show)
    case saved, downloaded, latest, account
    case actions(Episode)
}

@Observable @MainActor
final class WatchNavigation {
    var path = [WatchRoute]()
}

struct WatchHome: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    @Environment(CloudNotifications.self) private var notifications
    @State private var navigation = WatchNavigation()

    private var showingPlayer: Binding<Bool> {
        Binding(get: { notifications.showingRemoteNowPlaying || player.expanded }, set: { presented in
            if !presented {
                notifications.showingRemoteNowPlaying = false
                player.expanded = false
            }
        })
    }

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.path) {
            List {
                link("Account & Sync", "person.crop.circle", .account)
                link("Home", "house", .home)
                link("Library", "rectangle.stack", .library)
                link("Search", "magnifyingglass", .search)
            }
            .navigationTitle("Libo Player")
            .modifier(PlayerShortcut())
            .navigationDestination(for: WatchRoute.self) { route in
                destination(route).modifier(PlayerShortcut())
            }
        }
        .environment(navigation)
        .tint(.accentColor)
        .onChange(of: library.storageOwner) {
            navigation.path = navigation.path.last == .account ? [.account] : []
        }
        .sheet(isPresented: showingPlayer) {
            if notifications.showingRemoteNowPlaying {
                NowPlayingView()
            } else {
                WatchPlayer().modifier(WatchAlerts())
            }
        }
        .modifier(WatchAlerts(enabled: !notifications.showingRemoteNowPlaying))
    }

    private func link(_ title: LocalizedStringKey, _ symbol: String, _ route: WatchRoute) -> some View {
        NavigationLink(value: route) {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(Color.accentColor) }
        }
    }

    @ViewBuilder private func destination(_ route: WatchRoute) -> some View {
        switch route {
        case .home: WatchHomeSections(section: nil)
        case .homeSection(let section): WatchHomeSections(section: section)
        case .allShows, .following, .latest, .show:
            WatchCatalog(route: route)
        case .library:
            List {
                link("Following", "heart", .following)
                link("Saved", "bookmark", .saved)
                link("Downloaded", "arrow.down.circle", .downloaded)
                link("Latest Episodes", "clock", .latest)
            }.navigationTitle("Library")
        case .saved:
            List { WatchEpisodeRows(episodes: library.savedEpisodes, source: .saved) }
                .overlay { if library.savedEpisodes.isEmpty { WatchEmptySaved() } }
                .navigationTitle("Saved")
                .task(id: library.ready) { await library.checkSavedAvailability() }
        case .downloaded:
            WatchDownloaded()
        case .search:
            WatchSearch()
        case .account:
            WatchAccount()
        case .actions(let episode):
            WatchEpisodeActions(episode: episode)
        }
    }
}

struct WatchAlerts: ViewModifier {
    @Environment(PodcastLibrary.self) var library
    @Environment(PodcastPlayer.self) var player
    var enabled = true

    func body(content: Content) -> some View {
        content.alert("Libo Player", isPresented: Binding(get: { enabled && (library.message != nil || player.message != nil) },
            set: { if enabled && !$0 { library.message = nil; player.message = nil } })) {
            Button("Close", role: .cancel) {}
        } message: { Text(player.message ?? library.message ?? "") }
    }
}

private struct PlayerShortcut: ViewModifier {
    @Environment(PodcastPlayer.self) var player
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if player.current != nil {
                    Button {
                        player.expanded = true
                    } label: {
                        Image(systemName: "waveform")
                            .symbolRenderingMode(.monochrome)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .tint(Color(white: 0.18))
                    .accessibilityLabel("Now Playing")
                }
            }
        }
    }
}

private struct WatchEmptySaved: View {
    var body: some View {
        ContentUnavailableView {
            Label("No Saved Episodes", systemImage: "bookmark")
        } description: { Text("Swipe left on an episode, tap More, then Save.") }
        actions: { NavigationLink("Browse Shows", value: WatchRoute.allShows) }
    }
}

struct WatchAccount: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(CloudCoordinator.self) private var cloud
    @State private var confirming = false
    var body: some View {
        List {
            if library.isSignedIn {
                Label(library.profile?.name ?? AppLocalization.string("Connected"), systemImage: "person.crop.circle")
            } else {
                Text("Sign in on iPhone or iPad to connect through iCloud.")
            }
            Text(cloud.status).font(.footnote)
            Button("Sync Now") { cloud.synchronize() }.disabled(cloud.working)
            if library.isSignedIn {
                Button("Sign Out", role: .destructive) { confirming = true }
            }
        }
        .navigationTitle("Account & Sync")
        .alert("Sign out?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) {
                do { try library.signOut() } catch { library.message = LibraryError.message(for: error) }
            }
        } message: { Text(library.signOutMessage) }
    }

}

struct WatchArt: View {
    let address: String?
    let size: CGFloat
    var body: some View {
        WatchArtworkImage(address: address) {
            ZStack { Color.gray.opacity(0.24); Image(systemName: "waveform").foregroundStyle(.secondary) }
        }
        .frame(width: size, height: size).clipShape(.rect(cornerRadius: size * 0.14))
        .accessibilityHidden(true)
    }
}

struct WatchShowRow: View {
    let show: Show
    var body: some View {
        NavigationLink(value: WatchRoute.show(show)) {
            WatchCatalogLabel(title: show.name, artwork: show.artwork)
        }.accessibilityIdentifier("watch-show")
    }
}

struct WatchCatalogLabel: View {
    let title: String
    let artwork: String?

    var body: some View {
        HStack {
            WatchArt(address: artwork, size: 34)
            Text(title).lineLimit(2)
        }
    }
}
