import Foundation
import UIKit

enum AppInfo {
    /// Название берётся из `CFBundleDisplayName`, то есть из `APP_DISPLAY_NAME` в project.yml.
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""

    /// Версия (`MARKETING_VERSION`) и сборка (`CURRENT_PROJECT_VERSION`).
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    /// «1.0 (1)» — S16 → About, письмо в поддержку.
    static var versionText: String { "\(version) (\(build))" }

    /// Политика конфиденциальности. Страница появится на этапе 8 (Q6).
    static let privacyURL = URL(string: "https://alfapine.com/divecolorcorrector/privacy")!
    /// Условия: стандартное лицензионное соглашение Apple (EULA).
    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    /// Адрес поддержки. **Временный — владелец подтверждает до релиза** (plan.md, открытые пункты).
    static let supportEmail = "support@alfapine.com"

    /// Модель устройства: идентификатор железа («iPhone13,2»), на симуляторе — модель, которую он изображает.
    static var deviceModel: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// «iOS 27.0».
    @MainActor static var systemText: String {
        "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }
}
