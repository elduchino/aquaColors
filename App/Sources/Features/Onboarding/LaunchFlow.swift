import Foundation
import Observation

/// Первый запуск: онбординг S02 (один раз), S03 (пока доступ не запрошен), мягкий paywall S04 (один раз за всё время),
/// затем галерея. Флаги — в `UserDefaults`. Повтор онбординга — только из помощи S18 (S03 и S04 не повторяются).
///
/// Отладка (только Debug): `-AQUA_SKIP_ONBOARDING 1` — без онбординга и S04 (UI-тесты этапов 3–5);
/// `-AQUA_RESET_ONBOARDING 1` — флаги сбрасываются при запуске (UI-тест первого запуска).
@MainActor
@Observable
final class LaunchFlow {
    enum Step: Equatable {
        case onboarding
        case access
        case softPaywall
        case main
    }

    enum Key {
        static let onboardingCompleted = "launch.onboardingCompleted"
        static let softPaywallShown = "launch.softPaywallShown"
    }

    private(set) var onboardingCompleted: Bool
    private(set) var softPaywallShown: Bool
    /// Повтор онбординга из S18.
    private(set) var isReplaying = false

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, skip: Bool? = nil, reset: Bool? = nil) {
        self.defaults = defaults
        if reset ?? Self.debugFlag("AQUA_RESET_ONBOARDING", defaults: defaults) {
            defaults.removeObject(forKey: Key.onboardingCompleted)
            defaults.removeObject(forKey: Key.softPaywallShown)
        }
        let skip = skip ?? Self.debugFlag("AQUA_SKIP_ONBOARDING", defaults: defaults)
        onboardingCompleted = skip || defaults.bool(forKey: Key.onboardingCompleted)
        softPaywallShown = skip || defaults.bool(forKey: Key.softPaywallShown)
    }

    private static func debugFlag(_ key: String, defaults: UserDefaults) -> Bool {
        #if DEBUG
        return defaults.bool(forKey: key) || ProcessInfo.processInfo.environment[key] == "1"
        #else
        return false
        #endif
    }

    /// Какой экран показать сейчас.
    func step(accessShowsIntro: Bool, isPro: Bool) -> Step {
        if isReplaying || !onboardingCompleted { return .onboarding }
        if accessShowsIntro { return .access }
        if !softPaywallShown && !isPro { return .softPaywall }
        return .main
    }

    /// Continue на третьем слайде или Skip.
    func finishOnboarding() {
        if isReplaying {
            isReplaying = false
            return
        }
        onboardingCompleted = true
        defaults.set(true, forKey: Key.onboardingCompleted)
    }

    /// S04 закрыт (крестик, покупка): больше автоматически не показывается.
    func closeSoftPaywall() {
        softPaywallShown = true
        defaults.set(true, forKey: Key.softPaywallShown)
    }

    /// «Show onboarding again» в S18.
    func replayOnboarding() {
        isReplaying = true
    }
}
