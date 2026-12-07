import Foundation

enum AppInfo {
    /// Название берётся из `CFBundleDisplayName`, то есть из `APP_DISPLAY_NAME` в project.yml.
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
}
