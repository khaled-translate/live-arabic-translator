import Foundation
import Security

/// The Gemini key, entered once by hand and kept in the Keychain.
///
/// It is never shown again after it is saved, never logged, and never written anywhere else. The
/// repo is public, so the key must not travel through it, and this is the only place on the phone
/// that holds it.
enum GeminiKey {
    private static let service = "com.khaledtranslate.livearabictranslator.gemini"
    private static let account = "api-key"

    static var exists: Bool { (try? read())?.isEmpty == false }

    static func read() throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status == errSecItemNotFound { return "" }
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        guard !trimmed.isEmpty else { return }
        var attributes = base
        attributes[kSecValueData as String] = Data(trimmed.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    /// Wipes the stored key and says whether it is really gone. A delete that reports success
    /// without checking is how a button ends up looking live and doing nothing.
    @discardableResult
    static func delete() -> Result<Void, Error> {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(base as CFDictionary)
        let leftBehind = (try? read())?.isEmpty == false
        if leftBehind {
            return .failure(NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                                    userInfo: [NSLocalizedDescriptionKey: "the key is still in the keychain (OSStatus \(status))"]))
        }
        if status == errSecSuccess || status == errSecItemNotFound {
            return .success(())
        }
        return .failure(NSError(domain: NSOSStatusErrorDomain, code: Int(status)))
    }
}
