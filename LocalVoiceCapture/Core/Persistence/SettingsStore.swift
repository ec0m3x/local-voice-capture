import Foundation

/// Persistiert `AppSettings` als JSON-Blob in UserDefaults.
/// Ein einzelner Codable-Wert statt vieler einzelner Keys: atomar, versionierbar
/// und 1:1 auf Android (DataStore) übertragbar.
final class SettingsStore: @unchecked Sendable {
    private static let key = "appSettings.v1"
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "SettingsStore")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AppSettings {
        queue.sync {
            guard let data = defaults.data(forKey: Self.key),
                  let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
            else {
                return .default
            }
            return settings
        }
    }

    func save(_ settings: AppSettings) {
        queue.sync {
            guard let data = try? JSONEncoder().encode(settings) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    /// Einmal-Migration: liefert einen API-Key, der in einer früheren App-Version noch im
    /// Klartext im UserDefaults-Blob lag. `AppState` zieht ihn in die Keychain um und
    /// schreibt den Blob ohne Key neu. `nil`, wenn keiner (mehr) vorhanden ist.
    func legacyPlaintextAPIKey() -> String? {
        queue.sync {
            guard let data = defaults.data(forKey: Self.key),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let key = object["apiKey"] as? String,
                  !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return key
        }
    }
}
