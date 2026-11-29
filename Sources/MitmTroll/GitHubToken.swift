import Foundation
import Security

/// The GitHub token for private repositories, kept in the login keychain.
///
/// Only MitmTroll may read the item without asking. Addons run with the user's rights, and
/// any of them could read a token stored in a plain file; reading this item from anywhere
/// else makes macOS ask first.
///
/// Locally built apps are signed ad hoc, so every update changes MitmTroll's identity and
/// macOS asks once more, until the user chooses "Always Allow". Reading can therefore wait
/// for an answer for as long as nobody is at the Mac: never call these on the main thread.
enum GitHubToken {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let service = "io.github.hankvananhalt.mitmtroll"
    private static let account = "github-token"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// The token, or nil if none is saved. May wait for the user to allow access.
    static func read() throws -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether a token is saved. Only looks at the item's attributes, which doesn't ask.
    static func exists() -> Bool {
        var query = query
        query[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func save(_ token: String) throws {
        let data = Data(token.utf8)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "MitmTroll GitHub token"
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecInvalidOwnerEdit {
                // Created by an earlier build, which macOS treats as another app. Replace it.
                try deleteWithSecurityTool()
                status = SecItemAdd(item as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else { throw failure(status) }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecInvalidOwnerEdit { return try deleteWithSecurityTool() }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    /// The account and service identifying the item, for `security` on the command line.
    static var securityToolArguments: [String] { ["-s", service, "-a", account] }

    /// macOS refuses to let one app change or delete an item another app created
    /// (errSecInvalidOwnerEdit), and after an update MitmTroll counts as another app. Apple's
    /// `security` tool may delete it, without asking.
    private static func deleteWithSecurityTool() throws {
        let security = Process()
        security.executableURL = URL(filePath: "/usr/bin/security")
        security.arguments = ["delete-generic-password"] + securityToolArguments
        security.standardOutput = FileHandle.nullDevice
        security.standardError = FileHandle.nullDevice
        try security.run()
        security.waitUntilExit()
        // 44: not found, which is fine too.
        guard [0, 44].contains(security.terminationStatus) else {
            throw Failure(errorDescription: "Couldn't replace the token in the keychain (security exited with \(security.terminationStatus)).")
        }
    }

    /// Moves a token from the plain file earlier versions used into the keychain.
    static func migrate(from file: URL) throws {
        guard let data = try? Data(contentsOf: file) else { return }
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty, !exists() {
            try save(token)
        }
        try FileManager.default.removeItem(at: file)
    }

    private static func failure(_ status: OSStatus) -> Failure {
        switch status {
        case errSecUserCanceled, errSecAuthFailed:
            Failure(errorDescription: "MitmTroll wasn't allowed to use the token in the keychain. Sync again and choose “Always Allow”.")
        case errSecInteractionNotAllowed:
            Failure(errorDescription: "The keychain is locked, so the token can't be read right now.")
        default:
            Failure(errorDescription: "Keychain error \(status): \(SecCopyErrorMessageString(status, nil) as String? ?? "unknown")")
        }
    }
}
