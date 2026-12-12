import Foundation

// Only resources referenced by the latest catalog. Never persist the selection
// itself, the user's playback state, stream URLs, or a decision to grant access.
struct PremiereCache: Codable, Equatable {
    struct Artwork: Codable, Equatable {
        let thumbnail: Data
        let tint: CoverTint?
    }

    var episodes: [String: Episode] = [:]
    var artwork: [String: Artwork] = [:]

    func items(for home: StudioHome, currentAccess: (Episode) -> Episode) -> [String: Episode] {
        let ids = Set(home.selections.flatMap(\.episodeIDs))
        var result = episodes.filter { ids.contains($0.key) }.mapValues(currentAccess)
        // A fresh record from another shelf takes priority over an older title or access flag.
        for row in home.weekly + home.editors where ids.contains(row.id) {
            result[row.id] = row
        }
        return result
    }

    mutating func store(_ row: Episode) {
        episodes[row.id] = Episode(id: row.id, showID: row.showID, name: row.name,
                                   published: row.published, duration: row.duration,
                                   locked: row.locked || row.access != nil, played: false, artwork: row.artwork,
                                   track: nil, access: row.access, season: row.season,
                                   episodeNumber: row.episodeNumber, studioSeasonID: row.studioSeasonID)
    }

    actor Disk {
        static let shared = Disk()
        let file: URL

        init(file: URL = URL.cachesDirectory.appending(component: "premieres-v1.plist")) {
            self.file = file
        }

        func read() -> PremiereCache {
            guard let data = try? Data(contentsOf: file),
                  let cache = try? PropertyListDecoder().decode(PremiereCache.self, from: data)
            else { return PremiereCache() }
            return cache
        }

        func write(_ cache: PremiereCache) {
            guard let data = try? PropertyListEncoder().encode(cache) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }
}
