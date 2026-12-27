import UIKit

/// Готовые картинки примеров (`ExampleArt`) на диске: `Library/Caches/ExampleArt/<ключ>/*.jpg`. Ключ — версия и
/// сборка приложения + размер, поэтому новая сборка (в том числе с другим движком) считает картинки заново.
/// Система может очистить Caches — тогда просто новый рендер.
struct ExampleArtCache: Sendable {
    struct Art: @unchecked Sendable {
        var split: UIImage
        var original: UIImage
        var result: UIImage
        var videoSplit: UIImage
        var thumbs: [UIImage]
    }

    let root: URL
    let key: String

    static func key(version: String, build: String, maxSide: CGFloat) -> String {
        "\(version)-\(build)-\(Int(maxSide))"
    }

    /// Кэш приложения. В Debug в ключе ещё и дата исполняемого файла: номер сборки при разработке не меняется.
    static var standard: ExampleArtCache {
        var key = key(version: AppInfo.version, build: AppInfo.build, maxSide: ExampleArt.maxSide)
        #if DEBUG
        if let url = Bundle.main.executableURL,
           let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
            key += "-\(Int(date.timeIntervalSince1970))"
        }
        #endif
        return ExampleArtCache(root: URL.cachesDirectory.appending(path: "ExampleArt"), key: key)
    }

    private var directory: URL { root.appending(path: key) }

    private static let names = ["split", "original", "result", "video"]

    private static func thumbName(_ index: Int) -> String { "thumb\(index)" }

    private func url(_ name: String) -> URL { directory.appending(path: name + ".jpg") }

    private func image(_ name: String) -> UIImage? {
        guard let image = UIImage(contentsOfFile: url(name).path(percentEncoded: false)) else { return nil }
        // Декодировать здесь, в фоне, а не при первом показе на главном потоке.
        return image.preparingForDisplay() ?? image
    }

    /// Весь набор или `nil`. Вызывать не на главном потоке.
    func load(thumbCount: Int) -> Art? {
        let main = Self.names.compactMap(image)
        let thumbs = (0..<thumbCount).compactMap { image(Self.thumbName($0)) }
        guard main.count == Self.names.count, thumbs.count == thumbCount else { return nil }
        return Art(split: main[0], original: main[1], result: main[2], videoSplit: main[3], thumbs: thumbs)
    }

    /// Пишет набор целиком (через временную папку) и удаляет папки прошлых ключей.
    func save(_ art: Art) {
        let manager = FileManager.default
        let temporary = root.appending(path: "tmp-" + UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        let images = zip(Self.names, [art.split, art.original, art.result, art.videoSplit]).map { ($0, $1) }
            + art.thumbs.enumerated().map { (Self.thumbName($0.offset), $0.element) }
        do {
            try manager.createDirectory(at: temporary, withIntermediateDirectories: true)
            for (name, image) in images {
                guard let data = image.jpegData(compressionQuality: 0.95) else { return }
                try data.write(to: temporary.appending(path: name + ".jpg"))
            }
            for old in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where old.lastPathComponent != temporary.lastPathComponent {
                try? manager.removeItem(at: old)
            }
            try manager.moveItem(at: temporary, to: directory)
        } catch {}
    }
}
