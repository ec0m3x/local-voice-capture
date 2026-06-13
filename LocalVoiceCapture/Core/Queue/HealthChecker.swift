import Foundation
import Observation

/// Prüft alle 15 Minuten (Spezifikation), ob der Transkriptions-Dienst erreichbar ist,
/// und stößt bei Erreichbarkeit die Queue-Abarbeitung an. Zusätzliche Checks laufen
/// bei App-Start und nach jeder neuen Aufnahme (über `checkNow()`), damit der Nutzer
/// nicht bis zu 15 Minuten warten muss.
@MainActor
@Observable
final class HealthChecker {
    enum State: Equatable {
        case unknown      // noch nie geprüft / kein Endpoint konfiguriert
        case online
        case offline
    }

    private(set) var state: State = .unknown
    private(set) var lastChecked: Date?

    @ObservationIgnored private let apiClient: TranscriptionAPIClient
    @ObservationIgnored private let settingsProvider: @MainActor () -> AppSettings
    @ObservationIgnored private let interval: TimeInterval
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    /// Wird bei jedem Übergang auf "online" sowie bei jedem positiven Check gerufen –
    /// die Queue selbst dedupliziert über `isProcessing`.
    @ObservationIgnored var onHealthy: (@MainActor () async -> Void)?

    init(
        apiClient: TranscriptionAPIClient = TranscriptionAPIClient(),
        settingsProvider: @escaping @MainActor () -> AppSettings,
        interval: TimeInterval = 15 * 60
    ) {
        self.apiClient = apiClient
        self.settingsProvider = settingsProvider
        self.interval = interval
    }

    func start() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkNow()
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func stop() {
        timerTask?.cancel()
        timerTask = nil
    }

    func checkNow() async {
        let settings = settingsProvider()
        guard !settings.endpointURL.isEmpty else {
            state = .unknown
            return
        }
        let healthy = await apiClient.isHealthy(
            endpoint: settings.endpointURL,
            apiKey: settings.apiKey,
            profile: settings.backendProfile
        )
        lastChecked = Date()
        state = healthy ? .online : .offline
        if healthy {
            await onHealthy?()
        }
    }
}
