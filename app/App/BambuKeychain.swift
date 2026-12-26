import BambuCloud
import Foundation
import Security

/// The pass Bambu gives when the user signs in, in their login Keychain. The only real
/// `PassStore`: `AppEnvironment` makes it for an ordinary launch and for no other.
struct BambuKeychain: PassStore {
    private struct Refusal: LocalizedError {
        var status: OSStatus
        var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)" }
    }

    private var item: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "3-DPO Bambu sign-in", kSecAttrAccount: "Bambu"] }

    func pass() throws -> String? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Refusal(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    func save(_ pass: String) throws {
        let secret = Data(pass.utf8)
        var status = SecItemUpdate(item as CFDictionary, [kSecValueData: secret] as CFDictionary)
        if status == errSecItemNotFound {
            let new: [CFString: Any] = [kSecValueData: secret, kSecAttrLabel: "3-DPO: Bambu sign-in", kSecAttrSynchronizable: false]
            status = SecItemAdd(item.merging(new) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Refusal(status: status) }
    }

    func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Refusal(status: status) }
    }
}
