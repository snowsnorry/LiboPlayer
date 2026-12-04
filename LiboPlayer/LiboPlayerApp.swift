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
struct LiboPlayerApp: App {
    @UIApplicationDelegateAdaptor(CloudNotifications.self) private var notifications
    @Environment(\.scenePhase) private var phase
    @State private var library: PodcastLibrary
    @State private var player: PodcastPlayer
    @State private var cloud: CloudCoordinator
    init() {
        let catalog = PodcastLibrary()
        _cloud = State(initialValue: CloudCoordinator(library: catalog))
        _library = State(initialValue: catalog)
        _player = State(initialValue: PodcastPlayer(library: catalog))
    }
    var body: some Scene {
        WindowGroup {
            LibraryScreen().environment(library).environment(player).environment(cloud)
                .environment(\.locale, AppLocalization.locale)
                .task(id: phase) { if phase == .active { await cloud.whileActive() } }
        }
    }
}
