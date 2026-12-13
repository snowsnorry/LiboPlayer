import Foundation
import CryptoKit
import SQLite3

enum ListeningAction: String, Codable { case position, finished, reset, replay }
struct LibraryAction: Codable, Equatable {
    var episode: Episode?
    var bookmark: Bool?
    var playback: ListeningAction?
    var seconds: Double = 0
    var show: Show?
    var following: Bool?
    var transferredTo: String?

    func recordName(member: String) throws -> String {
        if let episode {
            return CloudEntry.name(member: member, episode: episode.id, bookmark: bookmark != nil)
        }
        guard member == CloudEntry.guest, following != nil, let show else { throw LibraryError.unavailable }
        return CloudEntry.name(member: member + "/follow", episode: show.id, bookmark: false)
    }

    var canTransfer: Bool {
        transferredTo == nil && (bookmark == true || following == true || playback != nil)
    }
}

struct LibraryRevision: Codable, Equatable {
    let id: String
    let time: Double
    let clock: [String: Int]
    let action: LibraryAction

    func succeeds(_ other: Self) -> Bool {
        clock != other.clock && other.clock.allSatisfy { clock[$0.key, default: 0] >= $0.value }
    }
}

/// Keep every causally maximal action. Dropping concurrent losers before a later
/// merge would make three-device results depend on arrival order.
struct LibraryRegister: Codable, Equatable {
    var frontier: [LibraryRevision] = []

    var winner: LibraryRevision? {
        frontier.max {
            if $0.action.bookmark != $1.action.bookmark {
                return $0.action.bookmark == true
            }
            return ($0.time, $0.id) < ($1.time, $1.id)
        }
    }

    mutating func write(_ action: LibraryAction, device: String, time: Double = Date().timeIntervalSince1970) {
        var clock: [String: Int] = [:]
        for revision in frontier {
            clock.merge(revision.clock, uniquingKeysWith: max)
        }
        clock[device, default: 0] += 1
        frontier = [LibraryRevision(id: UUID().uuidString, time: time, clock: clock, action: action)]
    }

    mutating func merge(_ incoming: Self) {
        let revisions = Dictionary((frontier + incoming.frontier).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
        frontier = revisions.filter { candidate in
            !revisions.contains { $0.succeeds(candidate) }
        }.sorted { $0.id < $1.id }
    }
}

struct CloudEntry: Codable {
    static let guest = "guest" // Studio member IDs are Telegram identifiers.
    let member: String
    var value: LibraryRegister
    var dirty: Bool
    var systemFields: Data?
    struct StudioMark: Codable, Equatable {
        let revision: String
        let played: Bool
    }
    var studioMark: StudioMark?

    let name: String

    func isFinished(serverPlayed: Bool) -> Bool {
        guard let action = value.winner?.action else { return member != Self.guest && serverPlayed }
        guard action.transferredTo == nil else { return false }
        switch action.playback {
        case .finished: return true
        case .position:
            // Studio can report completion before iCloud delivers the finishing device's revision.
            return member != Self.guest && serverPlayed && studioMark?.played != false
        case .reset, .replay, nil: return false
        }
    }

    // Older apps skip an empty frontier. They can keep syncing the same zone
    // without attempting to decode show follows as episode actions.
    private struct GuestPayload: Codable {
        var frontier: [LibraryRevision] = []
        let guest: LibraryRegister
    }

    func encodedRegister() throws -> Data {
        if member == Self.guest { return try JSONEncoder().encode(GuestPayload(guest: value)) }
        return try JSONEncoder().encode(value)
    }

    static func decodeRegister(_ data: Data, member: String) throws -> LibraryRegister {
        if member == guest { return try JSONDecoder().decode(GuestPayload.self, from: data).guest }
        return try JSONDecoder().decode(LibraryRegister.self, from: data)
    }

    // The listening filter looks up a record per episode. Format each possible byte only once.
    private static let hexByte = (0...255).map { String(format: "%02x", $0) }

    static func name(member: String, episode: String, bookmark: Bool) -> String {
        let key = [member, bookmark ? "bookmark" : "progress", episode]
        let bytes = key.map { String($0.utf8.count) + ":" + $0 }.joined()
        return SHA256.hash(data: Data(bytes.utf8)).map { hexByte[Int($0)] }.joined()
    }
}

/// Main-actor confinement is shared with the library and CKSyncEngine delegate.
/// Each entry contains both its visible state and its durable outbox flag.
@MainActor
final class CloudStore {
    private let db: OpaquePointer
    let device: String
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL = URL.applicationSupportDirectory.appending(component: "CloudLibrary.sqlite")) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // An iCloud backup may restore the database onto a second device.
        // Never restore its writer identity alongside the causal counters.
        var replicaURL = url.appendingPathExtension("replica")
        if FileManager.default.fileExists(atPath: replicaURL.path) {
            device = try String(contentsOf: replicaURL, encoding: .utf8)
        } else {
            device = UUID().uuidString
            try Data(device.utf8).write(to: replicaURL, options: .atomic)
        }
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try replicaURL.setResourceValues(attributes)
        var handle: OpaquePointer?
        let status = sqlite3_open(url.path, &handle)
        guard status == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw NSError(domain: "LiboSQLite", code: Int(status))
        }
        db = handle
        try execute("CREATE TABLE IF NOT EXISTS items (scope TEXT NOT NULL, key TEXT NOT NULL, value BLOB NOT NULL, PRIMARY KEY(scope,key))")
    }

    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        let status = sqlite3_exec(db, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw NSError(domain: "LiboSQLite", code: Int(status)) }
    }

    func transaction<T>(_ block: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try block()
            try execute("COMMIT")
            return result
        } catch { try? execute("ROLLBACK"); throw error }
    }

    private func statement<T>(_ sql: String, _ strings: [String], _ work: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &stmt, nil))
        guard let stmt else { throw NSError(domain: "LiboSQLite", code: -1) }
        defer { sqlite3_finalize(stmt) }
        for (index, string) in strings.enumerated() {
            try check(sqlite3_bind_text(stmt, Int32(index + 1), string, -1, Self.transient))
        }
        return try work(stmt)
    }

    private func check(_ code: Int32, expected: Int32 = SQLITE_OK) throws {
        guard code == expected else { throw NSError(domain: "LiboSQLite", code: Int(code)) }
    }

    func put<T: Encodable>(_ value: T, _ scope: String, _ key: String) throws {
        let data = try JSONEncoder().encode(value)
        try statement("INSERT OR REPLACE INTO items VALUES(?,?,?)", [scope, key]) { stmt in
            try data.withUnsafeBytes { try check(sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count), Self.transient)) }
            try check(sqlite3_step(stmt), expected: SQLITE_DONE)
        }
    }

    func remove(_ scope: String, _ key: String) throws {
        try statement("DELETE FROM items WHERE scope=? AND key=?", [scope, key]) { try check(sqlite3_step($0), expected: SQLITE_DONE) }
    }

    private func rows<T: Decodable>(_ type: T.Type, _ sql: String, _ arguments: [String]) throws -> [T] {
        try statement(sql, arguments) { stmt in
            var values: [T] = []
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                let data = Data(bytes: sqlite3_column_blob(stmt, 0), count: Int(sqlite3_column_bytes(stmt, 0)))
                values.append(try JSONDecoder().decode(type, from: data))
                status = sqlite3_step(stmt)
            }
            try check(status, expected: SQLITE_DONE)
            return values
        }
    }

    func get<T: Decodable>(_ type: T.Type, _ scope: String, _ key: String) throws -> T? {
        try rows(type, "SELECT value FROM items WHERE scope=? AND key=?", [scope, key]).first
    }

    func all<T: Decodable>(_ type: T.Type, _ scope: String) throws -> [T] {
        try rows(type, "SELECT value FROM items WHERE scope=?", [scope])
    }

    func write(_ action: LibraryAction, member: String, scope: String, time: Double = Date().timeIntervalSince1970,
               serverPlayed: Bool = false) throws -> CloudEntry {
        let key = try action.recordName(member: member)
        var entry = try get(CloudEntry.self, scope, key) ?? CloudEntry(member: member, value: LibraryRegister(), dirty: true, name: key)
        var writer = device
        if scope == "entries/local", let branch = try get(String.self, "localStorage", member) {
            writer += "/" + branch
        }
        var metadata = action
        metadata.episode = action.episode?.offlineMetadata
        metadata.episode?.description = nil
        metadata.show = action.show.map { Show(id: $0.id, name: $0.name, artwork: $0.artwork) }
        let wasFinished = entry.isFinished(serverPlayed: serverPlayed)
        entry.value.write(metadata, device: writer, time: time)
        if let mode = action.playback, mode != .position || wasFinished, let revision = entry.value.winner {
            entry.studioMark = CloudEntry.StudioMark(revision: revision.id, played: mode == .finished)
        }
        entry.dirty = true
        try put(entry, scope, key)
        return entry
    }

    func transferGuestEntry(_ entry: CloudEntry, from guestScope: String, to member: String, scope: String) throws
        -> (imported: CloudEntry?, receipt: CloudEntry)? {
        try transaction {
            guard entry.member == CloudEntry.guest, member != CloudEntry.guest,
                  let revision = entry.value.winner, revision.action.canTransfer,
                  try get(CloudEntry.self, "entries/" + guestScope, entry.name)?.value.winner?.id == revision.id else { return nil }
            let action = revision.action
            var imported: CloudEntry?
            if action.following == nil {
                let key = try action.recordName(member: member)
                let current = try get(CloudEntry.self, "entries/" + scope, key)?.value.winner
                let shouldImport = action.bookmark == true ? current?.action.bookmark != true : (current?.time ?? -.infinity) < revision.time
                if shouldImport {
                    imported = try write(action, member: member, scope: "entries/" + scope, time: revision.time)
                }
            }
            var consumed = action
            consumed.transferredTo = member
            let receipt = try write(consumed, member: CloudEntry.guest, scope: "entries/" + guestScope)
            return (imported, receipt)
        }
    }

    struct Cleanup: Codable {
        let session: String
        let storage: String
    }

    func finishCleanup(_ clean: (Cleanup) throws -> Void) throws {
        var firstFailure: Error?
        for job in try all(Cleanup.self, "cleanup") {
            do {
                try clean(job)
                try remove("cleanup", job.session)
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }

    struct LogoutIntent: Codable {
        let session: String
        let publicationBase: String?

        enum Mutation { case end, fence, none }

        func mutation(current: String?, active: Bool, changeTag: String?) -> Mutation {
            if current == session { return active ? .end : .none }
            // Invalidate a still-in-flight conditional login without displacing
            // the unrelated session currently stored in the register.
            if let publicationBase, publicationBase == (changeTag ?? "new") { return .fence }
            return .none
        }
    }

    func recordLogout(session: String, storage: String, member: String, scope: String, publishTo: String?, publicationBase: String? = nil, retireSession: Bool = true, final: LibraryAction?) throws {
        try transaction {
            if let final { _ = try write(final, member: member, scope: "entries/" + scope) }
            if retireSession { try put(true, "ended", session) }
            try put(Cleanup(session: session, storage: storage), "cleanup", session)
            if let publishTo {
                try put(LogoutIntent(session: session, publicationBase: publicationBase), "logout/" + publishTo, session)
            }
        }
    }

    static let libraryZoneToken = "libraryZoneToken"

    func receiveLibraryPage(_ incoming: [CloudEntry], token: Data, owner: String) throws -> [CloudEntry] {
        try transaction {
            let merged = try incoming.map { try receive($0, scope: "entries/" + owner) }
            try put(token, Self.libraryZoneToken, owner)
            return merged
        }
    }

    func receive(_ incoming: CloudEntry, scope: String) throws -> CloudEntry {
        let key = incoming.name
        var initial = incoming
        initial.studioMark = nil
        var entry = try get(CloudEntry.self, scope, key) ?? initial
        entry.value.merge(incoming.value)
        if let mark = entry.studioMark, let mode = entry.value.winner?.action.playback,
           mark.played != (mode == .finished) { entry.studioMark = nil }
        entry.dirty = entry.value != incoming.value
        entry.systemFields = incoming.systemFields
        try put(entry, scope, key)
        return entry
    }
}
