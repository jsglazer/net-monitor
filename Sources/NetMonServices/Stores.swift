import Foundation
import Security
import Synchronization

/// JSON files in one folder, written atomically.
public struct FolderStore: DataStore {
    private let folder: URL

    public init(folder: URL) { self.folder = folder }

    public func read(_ name: String) throws -> Data? {
        let file = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    public func write(_ data: Data, to name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    public func setAside(_ name: String) throws {
        let file = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        var copy = folder.appendingPathComponent(name + ".unreadable")
        var number = 2
        while FileManager.default.fileExists(atPath: copy.path) {
            copy = folder.appendingPathComponent("\(name).unreadable-\(number)")
            number += 1
        }
        try FileManager.default.moveItem(at: file, to: copy)
    }
}

/// Keeps everything in memory: replay mode and tests.
public final class MemoryStore: DataStore, CredentialStore {
    private let files = Mutex<[String: Data]>([:])
    private let key: Mutex<String?>

    public init(apiKey: String? = nil) { key = Mutex(apiKey) }

    public func read(_ name: String) -> Data? { files.withLock { $0[name] } }
    public func write(_ data: Data, to name: String) { files.withLock { $0[name] = data } }
    public func setAside(_ name: String) { files.withLock { $0[name + ".unreadable"] = $0.removeValue(forKey: name) } }
    public func apiKey() -> String? { key.withLock { $0 } }
    public func setAPIKey(_ newKey: String?) { key.withLock { $0 = newKey } }
}

/// The API key's only home: this app's own item in the login Keychain.
public struct KeychainStore: CredentialStore {
    public struct Failure: LocalizedError {
        let status: OSStatus
        public var errorDescription: String? {
            "Keychain: " + (SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")
        }
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.jsglazer.netmonitor", kSecAttrAccount: "unifi-api-key"]
    }

    public init() {}

    public func apiKey() throws -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(
            query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary,
            &result
        )
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func setAPIKey(_ key: String?) throws {
        guard let key else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        let value: [CFString: Any] = [kSecValueData: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            let attributes = query.merging(value) { $1 }.merging([kSecAttrLabel: "net-monitor UniFi API key"]) { $1 }
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
