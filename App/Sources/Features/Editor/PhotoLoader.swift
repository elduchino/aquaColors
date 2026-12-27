import CoreImage
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Что загружать у пары RAW + JPEG: настройка S16 «Load RAW photo / Load JPEG photo» (по умолчанию JPEG).
enum RAWPairPreference: String, CaseIterable, Identifiable, Sendable {
    case jpeg
    case raw

    var id: String { rawValue }
}

/// Какой ресурс ассета декодировать.
enum PhotoRepresentation: Equatable, Sendable {
    /// Основной ресурс (JPEG / HEIC / PNG; у ассета только с RAW — сам RAW, см. `isRAW`).
    case primary(isRAW: Bool)
    /// RAW из пары RAW + JPEG (`alternatePhoto`).
    case alternateRAW

    /// Ресурсы ассета → что декодировать. Чистая функция — проверяется тестом без PhotoKit.
    static func choose(resources: [(type: PHAssetResourceType, uti: String)], preference: RAWPairPreference) -> PhotoRepresentation {
        func isRAW(_ uti: String) -> Bool { UTType(uti)?.conforms(to: .rawImage) ?? false }
        let primary = resources.first { $0.type == .photo || $0.type == .fullSizePhoto }
        let alternate = resources.first { $0.type == .alternatePhoto && isRAW($0.uti) }
        guard let primary else { return .primary(isRAW: alternate != nil) }
        if isRAW(primary.uti) { return .primary(isRAW: true) }
        if alternate != nil, preference == .raw { return .alternateRAW }
        return .primary(isRAW: false)
    }
}

/// Загруженный кадр: полный размер с учётом ориентации, начало координат в (0, 0). Декодирование ленивое.
struct LoadedPhoto: @unchecked Sendable {
    let image: CIImage
    let isRAW: Bool
    /// Свойства исходного файла (`CGImageSourceCopyPropertiesAtIndex`): EXIF, GPS, TIFF, IPTC — для экспорта.
    var properties: [String: Any] = [:]

    init(image: CIImage, isRAW: Bool, properties: [String: Any] = [:]) {
        self.image = image
        self.isRAW = isRAW
        self.properties = properties
    }

    /// Свойства файла по его данным (без декодирования пикселей).
    static func properties(of data: Data) -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return [:] }
        return properties
    }

    var pixelSize: CGSize { image.extent.size }
}

enum PhotoLoadError: LocalizedError {
    case notFound
    case noData
    case undecodable

    var errorDescription: String? {
        switch self {
        case .notFound: String(localized: "editor.error.notFound")
        case .noData, .undecodable: String(localized: "editor.error.undecodable")
        }
    }
}

/// `PHAsset` → `CIImage` (текущая версия файла, с ориентацией; RAW — через `CIRAWFilter`).
enum PhotoLoader {
    static func load(assetID: String, preference: RAWPairPreference = .jpeg) async throws -> LoadedPhoto {
        if let example = ExampleMedia(assetID: assetID) {
            guard let url = example.url, let data = try? Data(contentsOf: url),
                  let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { throw PhotoLoadError.notFound }
            return LoadedPhoto(image: normalized(image), isRAW: false, properties: LoadedPhoto.properties(of: data))
        }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            throw PhotoLoadError.notFound
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let representation = PhotoRepresentation.choose(
            resources: resources.map { ($0.type, $0.uniformTypeIdentifier) }, preference: preference)
        switch representation {
        case .alternateRAW:
            guard let resource = resources.first(where: { $0.type == .alternatePhoto }) else { throw PhotoLoadError.noData }
            let data = try await resourceData(resource)
            return try decodeRAW(data, uti: resource.uniformTypeIdentifier)
        case .primary(let isRAW):
            let (data, uti, orientation) = try await imageData(asset)
            if isRAW || (UTType(uti)?.conforms(to: .rawImage) ?? false) {
                return try decodeRAW(data, uti: uti)
            }
            guard let image = CIImage(data: data, options: [.applyOrientationProperty: false]) else {
                throw PhotoLoadError.undecodable
            }
            return LoadedPhoto(image: normalized(image.oriented(orientation)), isRAW: false,
                               properties: LoadedPhoto.properties(of: data))
        }
    }

    private static func decodeRAW(_ data: Data, uti: String) throws -> LoadedPhoto {
        // `CIRAWFilter` сам применяет ориентацию из метаданных.
        guard let filter = CIRAWFilter(imageData: data, identifierHint: uti), let image = filter.outputImage else {
            throw PhotoLoadError.undecodable
        }
        return LoadedPhoto(image: normalized(image), isRAW: true, properties: LoadedPhoto.properties(of: data))
    }

    private static func normalized(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    private struct ImageData: @unchecked Sendable {
        let data: Data?
        let uti: String?
        let orientation: CGImagePropertyOrientation
        let error: Error?
    }

    private static func imageData(_ asset: PHAsset) async throws -> (Data, String, CGImagePropertyOrientation) {
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let result: ImageData = await withCheckedContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options,
                                                                    resultHandler: dataHandler(continuation))
        }
        if let error = result.error { throw error }
        guard let data = result.data else { throw PhotoLoadError.noData }
        return (data, result.uti ?? UTType.jpeg.identifier, result.orientation)
    }

    /// PhotoKit отвечает на своей очереди: замыкание создаётся вне `@MainActor`.
    private nonisolated static func dataHandler(
        _ continuation: CheckedContinuation<ImageData, Never>
    ) -> @Sendable (Data?, String?, CGImagePropertyOrientation, [AnyHashable: Any]?) -> Void {
        { data, uti, orientation, info in
            continuation.resume(returning: ImageData(data: data, uti: uti, orientation: orientation,
                                                     error: info?[PHImageErrorKey] as? Error))
        }
    }

    private static func resourceData(_ resource: PHAssetResource) async throws -> Data {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let collector = DataCollector()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().requestData(for: resource, options: options,
                                                         dataReceivedHandler: collector.append,
                                                         completionHandler: completion(continuation))
        }
        return collector.data
    }

    private nonisolated static func completion(_ continuation: CheckedContinuation<Void, Error>) -> @Sendable (Error?) -> Void {
        { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }

    private final class DataCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()

        var data: Data { lock.withLock { buffer } }

        @Sendable func append(_ chunk: Data) {
            lock.withLock { buffer.append(chunk) }
        }
    }
}
