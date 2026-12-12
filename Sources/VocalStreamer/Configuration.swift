import Foundation
import Security
import VocalStreamerCore

struct Configuration: Codable, Equatable {
    var port = "4455"
    var obsPassword = ""
    var botEnabled = false
    var botAddress = Bot.originalAddress
    var allowPlaintext = false
    var botPassword = ""

    func validated() throws -> (port: Int, bot: Bot?) {
        guard let port = Int(port), (1...65535).contains(port), !obsPassword.isEmpty else {
            throw SetupError.obs
        }
        guard botEnabled else { return (port, nil) }
        guard !botPassword.isEmpty else { throw SetupError.bot }
        let bot = try Bot(address: botAddress, allowPlaintext: allowPlaintext, password: botPassword)
        return (port, bot)
    }

    // Keep all connection details together in one device-local Keychain item.
    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.adamlearns.VocalStreamer",
            kSecAttrAccount as String: "connections",
        ]
    }

    static func load() throws -> Self? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
            let saved = try? JSONDecoder().decode(Self.self, from: data)
        else { throw SetupError.keychain }
        return saved
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        let value = [kSecValueData as String: data]
        var status = SecItemUpdate(Self.item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = Self.item
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SetupError.keychain }
    }
}

enum SetupError: LocalizedError {
    case obs, bot, keychain

    var errorDescription: String? {
        switch self {
        case .obs: "Enter a valid OBS port and WebSocket password."
        case .bot: "Enter the Abbott password or turn off bot commands."
        case .keychain: "Couldn’t access the VocalStreamer entry in your login keychain."
        }
    }
}
