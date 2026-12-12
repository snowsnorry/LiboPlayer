import UIKit

// Run with a booted iOS simulator from the repository root.
// xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" LiboPlayer/{AppLocalization,Episode,StudioCredential,StudioPayload,StudioSession,CoverTint,PremiereCache,PremiereBatch}.swift Tests/PremiereChecks.swift -o build/premiere-checks
// xcrun simctl spawn booted "$PWD/build/premiere-checks"
@main
struct PremiereChecks {
    @MainActor static func main() async throws {
        let path = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let disk = PremiereCache.Disk(file: path)
        defer { try? FileManager.default.removeItem(at: path) }
        try Data("invalid cache".utf8).write(to: path)
        let invalid = await disk.read()
        precondition(invalid == PremiereCache())

        let show = "show"
        let a = Episode(id: "a", showID: show, name: "First", published: 1, duration: 10,
                        locked: false, played: true, artwork: nil, track: "https://example.org/audio", access: .subscription)
        let b = Episode(id: "b", showID: show, name: "Second", published: 2, duration: 20,
                        locked: false, played: false, artwork: nil, track: nil)
        let address = "https://example.org/cover"
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        var cached = PremiereCache()
        cached.store(a)
        cached.artwork[address] = .init(thumbnail: image, tint: nil)
        await disk.write(cached)
        let restored = await disk.read()
        precondition(restored == cached)
        let metadata = restored.episodes["a"]!
        precondition(metadata.track == nil && !metadata.played && metadata.locked && metadata.access == .subscription)

        var selection = StudioHome.Selection(id: "s", title: "Current title", episodeIDs: ["a"], artwork: address)
        var home = StudioHome(selections: [selection])
        let items = restored.items(for: home) { item in
            var member = item
            member.locked = false
            return member
        }
        precondition(items["a"]?.locked == false)
        home.weekly = [a, b]
        precondition(restored.items(for: home) { $0 } == ["a": a])
        home.weekly = []
        let warm = PremiereBatch(selections: home.selections, cached: restored, disk: disk)
        warm.start(items: items)
        precondition(warm.cards?.first?.image != nil && warm.cards?.first?.selection.title == selection.title)

        selection = StudioHome.Selection(id: "s", title: "Updated", episodeIDs: ["b", "a"], artwork: address)
        home.selections = [selection]
        let added = PremiereBatch(selections: home.selections, cached: restored, disk: disk)
        added.start(items: items)
        precondition(added.cards == nil)
        added.receive(id: "b", row: b)
        precondition(added.cards?.first?.selection.episodeIDs == ["b", "a"])

        let stalled = PremiereBatch(selections: home.selections, cached: restored, disk: disk)
        stalled.start(items: items, deadline: .milliseconds(5))
        try await Task.sleep(for: .milliseconds(100))
        precondition(stalled.cards?.isEmpty == true)
        stalled.receive(id: "b", row: b)
        precondition(stalled.cards?.isEmpty == true)

        let failed = PremiereBatch(selections: home.selections, cached: restored, disk: disk)
        failed.start(items: items)
        failed.receive(id: "b", row: nil)
        precondition(failed.cards?.isEmpty == true)

        selection.artwork = "invalid"
        let changed = PremiereBatch(selections: [selection], cached: restored, disk: disk)
        changed.start(items: ["a": a, "b": b])
        precondition(changed.cards == nil)
        try await Task.sleep(for: .milliseconds(100))
        precondition(changed.cards?.isEmpty == true)

        home.selections = []
        precondition(restored.items(for: home) { $0 }.isEmpty)
        let empty = PremiereBatch(selections: [], cached: PremiereCache(), disk: disk)
        empty.start(items: [:])
        precondition(empty.cards?.isEmpty == true)
        print("Premiere cache, current access, ordering, timeout, failure and removal checks passed.")
    }
}
