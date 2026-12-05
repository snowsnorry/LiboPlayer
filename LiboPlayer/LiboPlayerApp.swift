import SwiftUI

@main
enum EntryPoint {
    @MainActor static func main() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LiboCloudProbe") { CloudProbe.main(); return }
        #endif
        LiboPlayerApp.main()
    }
}

@MainActor
final class PlaybackEnvironment {
    static let shared = PlaybackEnvironment()
    let library: PodcastLibrary
    let player: PodcastPlayer
    let cloud: CloudCoordinator

    private init() {
        let catalog = PodcastLibrary()
        library = catalog
        cloud = CloudCoordinator(library: catalog)
        player = PodcastPlayer(library: catalog)
    }
}

@MainActor
struct LiboPlayerApp: App {
    @UIApplicationDelegateAdaptor(CloudNotifications.self) private var notifications
    @Environment(\.scenePhase) private var phase
    private let playback = PlaybackEnvironment.shared
    var body: some Scene {
        WindowGroup {
            LibraryScreen().environment(playback.library).environment(playback.player).environment(playback.cloud)
                .environment(\.locale, AppLocalization.locale)
                .task(id: phase) { if phase == .active { await playback.cloud.whileActive() } }
        }
    }
}
