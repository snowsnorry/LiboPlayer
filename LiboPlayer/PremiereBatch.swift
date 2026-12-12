import SwiftUI
import UIKit

/// A catalog refresh creates a new batch. A published batch never grows
/// when a late image or episode finishes loading.
@Observable @MainActor
final class PremiereBatch {
    struct Card: Identifiable {
        let selection: StudioHome.Selection
        let image: UIImage?
        let tint: CoverTint?
        var id: String { selection.id }
    }

    private(set) var cards: [Card]?
    private let selections: [StudioHome.Selection]
    private var pendingIDs: Set<String>
    private var pendingImages: Set<String>
    private var images: [String: UIImage] = [:]
    private var cache = PremiereCache()
    private var previous: PremiereCache
    private let disk: PremiereCache.Disk
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var downloads: Task<Void, Never>?

    init(selections: [StudioHome.Selection], cached: PremiereCache, disk: PremiereCache.Disk = .shared) {
        self.disk = disk
        previous = cached
        self.selections = selections.filter { !$0.episodeIDs.isEmpty }
        pendingIDs = Set(self.selections.flatMap(\.episodeIDs))
        pendingImages = Set(self.selections.compactMap(\.artwork))
        for url in pendingImages {
            if let entry = cached.artwork[url], let image = UIImage(data: entry.thumbnail) {
                images[url] = image
                cache.artwork[url] = entry
                pendingImages.remove(url)
            }
        }
    }

    func start(items: [String: Episode], deadline: Duration = .seconds(4)) {
        update(items: items)
        guard cards == nil else { return }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: deadline)
            if !Task.isCancelled { self?.publish() }
        }
        let addresses = pendingImages
        guard !addresses.isEmpty else { return }
        downloads = Task { [weak self] in
            await withTaskGroup(of: (String, UIImage?).self) { group in
                for address in addresses {
                    group.addTask { (address, await Self.thumbnail(address)) }
                }
                for await (address, image) in group {
                    guard !Task.isCancelled, let self else { return }
                    if let image, let data = image.pngData() {
                        self.images[address] = image
                        self.cache.artwork[address] = .init(thumbnail: data, tint: CoverTint.sample(Image(uiImage: image)))
                    }
                    self.pendingImages.remove(address)
                    self.publishIfReady()
                }
            }
        }
    }

    private nonisolated static func thumbnail(_ address: String) async -> UIImage? {
        guard let url = URL(string: address), url.scheme == "https",
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let image = UIImage(data: data) else { return nil }
        return await image.byPreparingThumbnail(ofSize: CGSize(width: 228, height: 228))
    }

    func update(items: [String: Episode]) {
        guard cards == nil else { return }
        for id in pendingIDs {
            if let row = items[id] { receive(id: id, row: row) }
        }
        publishIfReady()
    }

    func receive(id: String, row: Episode?) {
        guard cards == nil, pendingIDs.remove(id) != nil else { return }
        if let row { cache.store(row) }
        publishIfReady()
    }

    private func publishIfReady() {
        if pendingImages.isEmpty && pendingIDs.isEmpty {
            publish()
        }
    }

    func cancel() {
        timeout?.cancel()
        downloads?.cancel()
    }

    private func publish() {
        guard cards == nil else { return }
        cancel()
        cards = selections.compactMap { selection in
            guard selection.episodeIDs.allSatisfy({ cache.episodes[$0] != nil }) else { return nil }
            let image = selection.artwork.flatMap { images[$0] }
            guard selection.artwork == nil || image != nil else { return nil }
            let tint = selection.artwork.flatMap { cache.artwork[$0]?.tint }
            return Card(selection: selection, image: image, tint: tint)
        }
        if previous != cache {
            Task { [cache, disk] in await disk.write(cache) }
        }
        previous = PremiereCache()
        cache = PremiereCache()
        images.removeAll()
    }
}
