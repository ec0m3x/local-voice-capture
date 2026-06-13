import Foundation
import Security

/// Sichere Ablage des API-Keys in der **macOS-Keychain** (Security-Framework) statt
/// im Klartext in UserDefaults. Ein einzelnes Generic-Password-Item (Service + Account).
///
/// Auf Android entspräche das dem Android Keystore / EncryptedSharedPreferences –
/// die UI-/Settings-Schicht bleibt davon unberührt, sie sieht weiter nur `apiKey`.
final class KeychainStore: @unchecked Sendable {
    private let service: String
    private let account: String

    init(
        service: String = "de.sks-concept.LocalVoiceCapture",
        account: String = "transcription-api-key"
    ) {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// Liest den gespeicherten Key; `nil`, wenn keiner abgelegt ist.
    func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty
        else { return nil }
        return key
    }

    /// Speichert den Key idempotent (anlegen oder aktualisieren). Leerer Key = löschen.
    @discardableResult
    func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return delete() }

        let data = Data(trimmed.utf8)
        // Erst Update versuchen, sonst neu anlegen.
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        // Nach erstem Geräte-Unlock verfügbar (kein iCloud-Sync, nur dieses Gerät).
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func delete() -> Bool {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
