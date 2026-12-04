import Foundation
import Security

enum StudioMembership: Codable, Equatable {
    case inactive
    case active(until: Date?, custom: Bool)
    case permanent

    init?(user: [String: Any]) {
        guard let paid = user["paid"], !(paid is NSNull) else { return nil }
        if !StudioPayload.flag(paid) { self = .inactive }
        else if StudioPayload.flag(user["forcePaid"]) { self = .permanent }
        else { self = .active(until: Self.endDate(user["paidTill"]), custom: StudioPayload.flag(user["customPaid"])) }
    }

    var telegramURL: URL? {
        switch self {
        case .inactive: URL(string: "https://telegram.me/tribute/app?startapp=s1vK")
        case .active(_, false): URL(string: "https://telegram.me/tribute/app?startapp=lL2ZvbGxvd2VyL3N1YnNjcmlwdGlvbnM=")
        default: nil
        }
    }

    private static func endDate(_ value: Any?) -> Date? {
        if let timestamp = value as? [String: Any], let seconds = timestamp["_seconds"] as? NSNumber {
            return Date(timeIntervalSince1970: seconds.doubleValue)
        }
        if let milliseconds = value as? NSNumber {
            return Date(timeIntervalSince1970: milliseconds.doubleValue / 1000)
        }
        guard let string = value as? String else { return nil }
        return (try? Date(string, strategy: .iso8601)) ??
            (try? Date(string, strategy: .iso8601.time(includingFractionalSeconds: true))) ??
            (try? Date(string, strategy: Date.ISO8601FormatStyle().year().month().day()))
    }
}

struct StudioProfile: Codable, Equatable {
    let name: String?
    let username: String?
    let membership: StudioMembership?

    var initials: String? {
        guard let words = name?.split(whereSeparator: { $0.isWhitespace }), let first = words.first?.first else { return nil }
        let last = words.count > 1 ? words.last?.first : nil
        return [first, last].compactMap { $0 }.map { String($0).uppercased() }.joined()
    }

    init(user: [String: Any]) {
        membership = StudioMembership(user: user)
        let parts = ["first_name", "last_name"].compactMap { user[$0] as? String }
        let fullName = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        name = fullName.isEmpty ? nil : fullName
        let handle = (user["username"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let bareHandle = handle.drop(while: { $0 == "@" })
        username = bareHandle.isEmpty ? nil : String(bareHandle)
    }
}

struct StudioCredential: Codable, Equatable {
    let token: String
    let signedIn: Bool
    var accountID: String? = nil
    var profile: StudioProfile? = nil

    var sessionID: String?
    var cloudAccount: String?
    var replacesSession: String?
    var joinedCloud: Bool?
    var publicationBase: String?
    var libraryAccount: String?

    enum CloudDecision: Equatable { case join, publish, ended, followCloud, idle }

    static func cloudDecision(local: Self?, owner: String, currentID: String?, active: Bool, changeTag: String?) -> CloudDecision {
        guard let local, let id = local.sessionID,
              local.cloudAccount == nil || local.cloudAccount == owner else { return active ? .followCloud : .idle }
        if currentID == id { return active ? .join : .ended }
        if local.joinedCloud == true { return active ? .followCloud : .ended }
        if let base = local.publicationBase, base != (changeTag ?? "new") { return active ? .followCloud : .idle }
        if !active || (local.replacesSession == currentID && currentID != nil && local.cloudAccount == owner) {
            return .publish
        }
        return .followCloud
    }

    var storageKey: String?
    var storageOwner: String? {
        guard let accountID else { return nil }
        return storageKey ?? (cloudAccount ?? "local") + "/" + accountID
    }

    private static func sharedQuery(_ id: String) throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "LiboKeychainGroup") as? String else { throw LibraryError.unavailable }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrAccessGroup as String: group,
                kSecAttrSynchronizable as String: true, kSecAttrService as String: "LiboStudioSession",
                kSecAttrAccount as String: id]
    }

    static func sharedToken(_ id: String) throws -> String? {
        var query = try sharedQuery(id)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, let token = String(data: bytes, encoding: .utf8) else { throw LibraryError.unavailable }
        return token
    }

    func shareToken(_ id: String) throws {
        let query = try Self.sharedQuery(id)
        let fields: [String: Any] = [kSecValueData as String: Data(token.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemAdd(query.merging(fields) { _, rhs in rhs } as CFDictionary, nil)
        if status == errSecDuplicateItem, try Self.sharedToken(id) == token { return }
        guard status == errSecSuccess else { throw LibraryError.unavailable }
    }

    static func forgetSharedToken(_ id: String) throws {
        let status = SecItemDelete(try sharedQuery(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LibraryError.unavailable }
    }

    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.liboplayer.ios.studio",
        kSecAttrAccount as String: "play.libolibo.me"
    ]

    static func saved() throws -> Self? {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw LibraryError.unavailable }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func removeForSignOut() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LibraryError.unavailable }
    }

    func save() throws {
        let fields: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(Self.item as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            let newItem = Self.item.merging(fields) { _, new in new }
            status = SecItemAdd(newItem as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LibraryError.unavailable }
    }
}
