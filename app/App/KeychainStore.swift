import Core
import Foundation
import Security

/// The person's API keys in their login Keychain, one item for each agent. The only real
/// `APIKeyStore`: `AppEnvironment` makes it, for an ordinary launch and for no other.
struct KeychainStore: APIKeyStore {
    private struct Refusal: LocalizedError {
        var status: OSStatus
        var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)" }
    }

    private func item(_ agent: AgentKind) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "3-DPO API key", kSecAttrAccount: agent.rawValue]
    }

    /// Asks for what is written on the item and not for what is in it.
    func hasKey(for agent: AgentKind) throws -> Bool {
        let status = SecItemCopyMatching(item(agent).merging([kSecReturnAttributes: true]) { $1 } as CFDictionary, nil)
        guard status != errSecItemNotFound else { return false }
        guard status == errSecSuccess else { throw Refusal(status: status) }
        return true
    }

    func key(for agent: AgentKind) throws -> APIKey? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item(agent).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Refusal(status: status) }
        return APIKey(String(decoding: data, as: UTF8.self))
    }

    func save(_ key: APIKey, for agent: AgentKind) throws {
        let secret = Data(key.reveal().utf8)
        var status = SecItemUpdate(item(agent) as CFDictionary, [kSecValueData: secret] as CFDictionary)
        if status == errSecItemNotFound {
            let new: [CFString: Any] = [
                kSecValueData: secret, kSecAttrLabel: "3-DPO: API key for \(agent.displayName)", kSecAttrSynchronizable: false,
            ]
            status = SecItemAdd(item(agent).merging(new) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Refusal(status: status) }
    }

    func remove(for agent: AgentKind) throws {
        let status = SecItemDelete(item(agent) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Refusal(status: status) }
    }
}
