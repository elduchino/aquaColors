import Observation
import Photos
import PhotosUI
import UIKit

/// Состояние доступа к медиатеке с точки зрения экранов S03 / S06.
enum PhotoAccessState: Equatable, Sendable {
    /// Система ещё не спрашивала: показывается S03 (или, после Not now, пустое состояние с Allow access).
    case notDetermined
    /// Полный доступ — вся библиотека.
    case full
    /// iOS Limited — только выбранные файлы и плашка «You selected N photos».
    case limited
    /// Отказ или ограничение родительским контролем — пустое состояние с Open Settings.
    case denied

    init(_ status: PHAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .authorized: self = .full
        case .limited: self = .limited
        case .denied, .restricted: self = .denied
        @unknown default: self = .denied
        }
    }

    /// Можно читать библиотеку (сетка).
    var canRead: Bool { self == .full || self == .limited }
}

/// Доступ `.readWrite` к «Фото»: текущий статус, запрос, системный выбор Limited, переход в Настройки.
@MainActor
@Observable
final class PhotoAccess {
    private(set) var state: PhotoAccessState
    /// S03 закрыт кнопкой Not now в этом запуске (статус остаётся `notDetermined`).
    var introDismissed = false

    init(state: PhotoAccessState? = nil) {
        self.state = state ?? PhotoAccessState(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Показывать ли S03 вместо галереи.
    var showsIntro: Bool { state == .notDetermined && !introDismissed }

    /// Системный диалог (Allow access на S03 или в пустом состоянии).
    func request() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        state = PhotoAccessState(status)
    }

    /// Статус мог поменяться в Настройках, пока приложение было в фоне.
    func refresh() {
        state = PhotoAccessState(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Системный экран выбора файлов (Limited): «Select more photos». Сетка обновится
    /// через `PHPhotoLibraryChangeObserver`.
    func presentLimitedPicker() {
        guard let controller = UIApplication.shared.topViewController else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller)
    }

    func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

extension UIApplication {
    /// Верхний контроллер активной сцены — для системных экранов UIKit (Limited picker).
    var topViewController: UIViewController? {
        let scene = connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var controller = scene?.keyWindow?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        return controller
    }
}
