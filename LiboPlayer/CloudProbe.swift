import CloudKit
import Security
import SwiftUI

/// Development-only, opt-in probe. The nonce has no Studio credentials or library data.
#if DEBUG
@MainActor
struct CloudProbe: App {
    #if os(watchOS)
    @WKApplicationDelegateAdaptor(CloudNotifications.self) private var notifications
    #else
    @UIApplicationDelegateAdaptor(CloudNotifications.self) private var notifications
    #endif
    @State private var report = "Checking iCloud…"
    var body: some Scene {
        WindowGroup { Text(report).task { report = await Self.run() } }
    }

    private static func run() async -> String {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-LiboCloudProbe"),
              arguments.indices.contains(index + 1) else { return "Missing device role" }
        let role = arguments[index + 1]
        guard ["phone", "pad", "watch"].contains(role) else { return "Unknown device role" }
        let run = arguments.indices.contains(index + 2) ? arguments[index + 2] : "development"
        var lines: [String] = []
        do {
            let database = CKContainer(identifier: CloudCoordinator.containerID).privateCloudDatabase
            let zone = CKRecordZone(zoneName: "LiboDevelopmentProbe")
            _ = try await database.save(zone)
            guard let group = Bundle.main.object(forInfoDictionaryKey: "LiboKeychainGroup") as? String else { return "Missing group entitlement" }
            func query(_ device: String) -> [String: Any] {
                [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "LiboDevelopmentProbe",
                 kSecAttrAccount as String: device, kSecAttrAccessGroup as String: group, kSecAttrSynchronizable as String: true]
            }
            func recordID(_ device: String) -> CKRecord.ID { CKRecord.ID(recordName: device, zoneID: zone.zoneID) }
            let nonce = Data(UUID().uuidString.utf8)
            let fields: [String: Any] = [kSecValueData as String: nonce, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
            var status = SecItemUpdate(query(role) as CFDictionary, fields as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query(role).merging(fields) { _, rhs in rhs } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            let record: CKRecord
            do { record = try await database.record(for: recordID(role)) }
            catch let error as CKError where error.code == .unknownItem { record = CKRecord(recordType: "LibraryEntry", recordID: recordID(role)) }
            record["value"] = nonce
            record["member"] = run
            _ = try await database.save(record)
            let peers = arguments.indices.contains(index + 3) ? [arguments[index + 3]] : ["phone", "pad", "watch"].filter { $0 != role }
            for attempt in 0..<12 {
                lines = []
                var complete = true
                for device in peers {
                    var value: CFTypeRef?
                    var lookup = query(device)
                    lookup[kSecReturnData as String] = true
                    let result = SecItemCopyMatching(lookup as CFDictionary, &value)
                    let peer = try? await database.record(for: recordID(device))
                    let seenRecord = (peer?["member"] as? String) == run
                    let matches = seenRecord && result == errSecSuccess && (value as? Data) == (peer?["value"] as? Data)
                    lines.append("\(device): CloudKit = \(seenRecord), matching Keychain = \(matches)")
                    complete = complete && matches
                }
                if complete || attempt == 11 { break }
                try await Task.sleep(for: .seconds(5))
            }
        } catch { lines.append("Probe failed: \((error as NSError).domain) \((error as NSError).code)") }
        let result = lines.joined(separator: "\n")
        print(result)
        return result

    }
}
#endif
