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
}
