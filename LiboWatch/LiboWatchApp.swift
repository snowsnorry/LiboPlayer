import SwiftUI

@main
enum EntryPoint {
    @MainActor static func main() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LiboCloudProbe") { CloudProbe.main(); return }
        #endif
        LiboWatchApp.main()
    }
}
 @MainActor
struct LiboWatchApp: App {
    @WKApplicationDelegateAdaptor(CloudNotifications.self) private var notifications
    @State private var library: PodcastLibrary
    @State private var player: PodcastPlayer
    @State private var cloud: CloudCoordinator
    @State private var downloads: WatchDownloads
    @Environment(\.scenePhase) private var phase

    init() {
        let library = PodcastLibrary()
        _downloads = State(initialValue: WatchDownloads(library: library))
        _library = State(initialValue: library)
        _player = State(initialValue: PodcastPlayer(library: library))
        _cloud = State(initialValue: CloudCoordinator(library: library))
    }

    var body: some Scene {
        WindowGroup {
            WatchHome()
                .environment(library).environment(player).environment(cloud).environment(downloads)
                .environment(\.locale, AppLocalization.locale)
                .task(id: phase) { if phase == .active { await cloud.whileActive() } }
                .task(id: ObjectIdentifier(library.session)) {
                    if !library.ready { await library.refresh(quietIfCached: true) }
                }
                .task(id: phase == .active ? library.account : nil) {
                    if phase == .active { await player.refreshListeningWhileActive() }
                }
                .onChange(of: library.storageOwner) { player.useAccount(); downloads.resume() }
                .onChange(of: phase) { _, phase in if phase == .active { downloads.resume(retryWaiting: true) } else { player.save(publish: player.playing) } }
        }
    }
}
