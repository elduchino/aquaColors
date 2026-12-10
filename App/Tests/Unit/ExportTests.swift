import AquaEngine
import AquaVideo
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DiveColorCorrector

/// Экспорт S13: метаданные, ориентация, формат, знак, совпадение с превью, оценка размера, временные файлы.
struct ExportTests {
    // MARK: Синтетика

    /// «Подводный» кадр с текстурой на нескольких масштабах (как у фото: детали + плавные переходы).
    static func underwaterImage(width: CGFloat, height: CGFloat) -> CIImage {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0, y: height),
            "inputColor0": CIColor(red: 0.05, green: 0.35, blue: 0.45), "inputColor1": CIColor(red: 0.15, green: 0.65, blue: 0.75),
        ])!.outputImage!
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
        let coarse = noise.transformed(by: CGAffineTransform(scaleX: 40, y: 40))
            .applyingGaussianBlur(sigma: 30).cropped(to: rect)
        let fine = noise.applyingGaussianBlur(sigma: 1.2).cropped(to: rect)
        let detail = fine.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.08, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.08, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.08, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -0.04, y: -0.04, z: -0.04, w: 0),
        ])
        let blotches = coarse.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.25, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.2, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.15, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -0.12, y: -0.1, z: -0.07, w: 0),
        ])
        return detail.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey:
            blotches.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: gradient])])
            .cropped(to: rect)
    }

    /// Свойства «как у iPhone»: EXIF с датой, GPS, TIFF с моделью и ориентацией 6, служебный MakerApple.
    static var sourceProperties: [String: Any] { [
        kCGImagePropertyOrientation as String: 6,
        kCGImagePropertyExifDictionary as String: [
            kCGImagePropertyExifDateTimeOriginal as String: "2026:04:22 07:26:04",
            kCGImagePropertyExifFNumber as String: 2.2,
            kCGImagePropertyExifISOSpeedRatings as String: [40],
            kCGImagePropertyExifSubjectArea as String: [100, 100, 50, 50],
        ],
        kCGImagePropertyGPSDictionary as String: [
            kCGImagePropertyGPSLatitude as String: 27.25, kCGImagePropertyGPSLatitudeRef as String: "N",
            kCGImagePropertyGPSLongitude as String: 33.81, kCGImagePropertyGPSLongitudeRef as String: "E",
        ],
        kCGImagePropertyTIFFDictionary as String: [
            kCGImagePropertyTIFFModel as String: "iPhone 16 Pro Max", kCGImagePropertyTIFFMake as String: "Apple",
            kCGImagePropertyTIFFOrientation as String: 6,
        ],
        kCGImagePropertyMakerAppleDictionary as String: ["1": 1],
    ] }

    static func photo(width: CGFloat = 1200, height: CGFloat = 800) -> LoadedPhoto {
        LoadedPhoto(image: underwaterImage(width: width, height: height), isRAW: false, properties: sourceProperties)
    }

    static func wandParams(for photo: LoadedPhoto) -> (Params, Analysis) {
        let result = Analyzer().analyze(photo.image)
        return (result.params, result.analysis)
    }

    static func tempURL(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ExportTests-\(UUID().uuidString).\(ext)")
    }

    static func properties(_ url: URL) throws -> [String: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    }

    /// Средняя разница по каналам (0…255) двух кадров одного размера в области `rect`.
    static func meanDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, reduce: String = "CIAreaAverage") -> Double {
        // Как в файле (8 бит): значения вне 0…1 расширенного диапазона не считаются.
        let difference = a.applyingFilter("CIColorClamp")
            .applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: b.applyingFilter("CIColorClamp")])
            .cropped(to: rect)
            .applyingFilter(reduce, parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        // Пиксель среднего лежит в начале своего extent (не обязательно в 0, 0) — перенести в начало координат.
        let average = difference.transformed(by: CGAffineTransform(translationX: -difference.extent.minX, y: -difference.extent.minY))
        var pixel = [Float](repeating: 0, count: 4)
        RenderContext.shared.render(average, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                    format: .RGBAf, colorSpace: RenderContext.displayP3)
        return Double(pixel[0] + pixel[1] + pixel[2]) / 3 * 255
    }

    // MARK: Метаданные и формат

    @Test func propertiesKeepDateGPSCameraAndNormalizeOrientation() {
        let settings = PhotoExportSettings(format: .heif, quality: 0.8)
        let out = PhotoExporter.exportProperties(source: Self.sourceProperties, size: CGSize(width: 800, height: 1200),
                                                 settings: settings)
        #expect(out[kCGImagePropertyOrientation as String] as? Int == 1)
        let tiff = out[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        #expect(tiff?[kCGImagePropertyTIFFOrientation as String] as? Int == 1)
        #expect(tiff?[kCGImagePropertyTIFFModel as String] as? String == "iPhone 16 Pro Max")
        let exif = out[kCGImagePropertyExifDictionary as String] as? [String: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:04:22 07:26:04")
        #expect(exif?[kCGImagePropertyExifPixelXDimension as String] as? Int == 800)
        #expect(exif?[kCGImagePropertyExifPixelYDimension as String] as? Int == 1200)
        #expect(exif?[kCGImagePropertyExifSubjectArea as String] == nil)
        #expect(out[kCGImagePropertyGPSDictionary as String] != nil)
        #expect(out[kCGImagePropertyMakerAppleDictionary as String] == nil)
        #expect(out[kCGImageDestinationLossyCompressionQuality as String] as? Double == 0.8)
        let png = PhotoExporter.exportProperties(source: [:], size: .zero, settings: PhotoExportSettings(format: .png))
        #expect(png[kCGImageDestinationLossyCompressionQuality as String] == nil)
    }

    @Test(arguments: PhotoExportFormat.available)
    func writtenFileHasFormatSizeMetadataAndP3(format: PhotoExportFormat) throws {
        let photo = Self.photo()
        let (params, analysis) = Self.wandParams(for: photo)
        let url = Self.tempURL(format.fileExtension)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = PhotoExporter.render(photo, params: params, analysis: analysis, watermark: nil)
        try PhotoExporter.write(image, sourceProperties: photo.properties, settings: PhotoExportSettings(format: format), to: url)

        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == format.type.identifier)
        let props = try Self.properties(url)
        #expect(props[kCGImagePropertyPixelWidth as String] as? Int == 1200)
        #expect(props[kCGImagePropertyPixelHeight as String] as? Int == 800)
        #expect((props[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1)
        #expect(props[kCGImagePropertyProfileName as String] as? String == "Display P3")
        if format != .png {
            // PNG хранит EXIF не во всех ридерах — дата и GPS проверяются у JPEG и HEIF.
            let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
            #expect(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:04:22 07:26:04")
            let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any]
            #expect((gps?[kCGImagePropertyGPSLatitude as String] as? Double).map { abs($0 - 27.25) < 0.001 } == true)
            let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            #expect(tiff?[kCGImagePropertyTIFFSoftware as String] as? String == AppInfo.displayName)
        }
    }

    @Test func lowerQualityGivesSmallerJPEG() throws {
        let photo = Self.photo()
        let image = PhotoExporter.render(photo, params: Params(), analysis: .identity, watermark: nil)
        var sizes: [Int] = []
        for quality in [1.0, 0.5] {
            let url = Self.tempURL("jpg")
            defer { try? FileManager.default.removeItem(at: url) }
            try PhotoExporter.write(image, sourceProperties: [:], settings: PhotoExportSettings(format: .jpeg, quality: quality), to: url)
            sizes.append(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        #expect(sizes[1] < sizes[0])
    }

    // MARK: Знак и совпадение с превью

    @MainActor @Test func watermarkOnlyForFreeAndOnlyInCorner() {
        let photo = Self.photo()
        let (params, analysis) = Self.wandParams(for: photo)
        let pro = PhotoExporter.render(photo, params: params, analysis: analysis, watermark: ProAccess(isPro: true).watermark)
        let free = PhotoExporter.render(photo, params: params, analysis: analysis, watermark: ProAccess(isPro: false).watermark)
        let extent = photo.image.extent
        let mark = ProAccess.freeWatermark.frame(in: extent)!
        // Надпись тонкая и полупрозрачная: в среднем по рамке разница мала, поэтому — максимум.
        let inMark = Self.meanDifference(pro, free, in: mark, reduce: "CIAreaMaximum")
        #expect(inMark > 40, "mark max \(inMark)")
        let left = CGRect(x: 0, y: 0, width: extent.width / 2, height: extent.height)
        let outside = Self.meanDifference(pro, free, in: left)
        #expect(outside < 0.05, "outside \(outside)")
    }

    /// Экспорт полного размера, уменьшенный до размера превью, совпадает с превью (тот же конвейер на копии).
    @MainActor @Test func exportMatchesPreview() throws {
        let photo = Self.photo(width: 3000, height: 2000)
        let (params, analysis) = Self.wandParams(for: photo)
        let watermark = ProAccess.freeWatermark
        let sample = try #require(PhotoExporter.estimateSample(photo, params: params, analysis: analysis, watermark: watermark))
        let preview = CIImage(cgImage: sample)
        let scale = preview.extent.width / photo.image.extent.width
        let full = PhotoExporter.render(photo, params: params, analysis: analysis, watermark: watermark)
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        let rendered = try #require(RenderContext.shared.createCGImage(full, from: preview.extent, format: .RGBA8,
                                                                        colorSpace: RenderContext.displayP3))
        let difference = Self.meanDifference(CIImage(cgImage: rendered), preview, in: preview.extent.insetBy(dx: 8, dy: 8))
        #expect(difference < 2.5, "mean |Δ| \(difference) / 255")
    }

    // MARK: Оценка размера

    @Test(arguments: PhotoExportFormat.available)
    func estimateWithin30Percent(format: PhotoExportFormat) throws {
        let photo = Self.photo(width: 4000, height: 3000)
        let (params, analysis) = Self.wandParams(for: photo)
        let settings = PhotoExportSettings(format: format)
        let sample = try #require(PhotoExporter.estimateSample(photo, params: params, analysis: analysis, watermark: nil))
        let estimate = try #require(PhotoExporter.estimatedBytes(sample: sample, fullSize: photo.pixelSize, settings: settings))
        let url = Self.tempURL(format.fileExtension)
        defer { try? FileManager.default.removeItem(at: url) }
        try PhotoExporter.write(PhotoExporter.render(photo, params: params, analysis: analysis, watermark: nil),
                                sourceProperties: [:], settings: settings, to: url)
        let actual = Double(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let ratio = Double(estimate) / actual
        #expect(ratio > 0.7 && ratio < 1.3, "\(format) estimate/actual \(ratio)")
    }

    @Test func videoEstimateAndResolutions() {
        let facts = VideoFacts(width: 2160, height: 3840, duration: 10, videoBitrate: 16_000_000, audioBitrate: 256_000, isHDR: true)
        #expect(VideoResolution.options(shortSide: facts.shortSide) == [.original, .p1080, .p720])
        #expect(VideoResolution.options(shortSide: 1080) == [.original, .p720])
        #expect(VideoResolution.options(shortSide: 720) == [.original])
        #expect(VideoResolution.p1080.effectiveMaxShortSide(shortSide: 720) == nil)
        let original = Double(facts.estimatedBytes(.original))
        #expect(abs(original - 10 * (16_000_000 + 256_000) / 8) / original < 0.05)
        #expect(facts.estimatedBytes(.p1080) < facts.estimatedBytes(.original) / 3)
    }

    // MARK: Файлы и ошибки

    @Test func outputNameAndTempCleanup() throws {
        #expect(ExportFiles.outputName(source: "IMG_4480.JPG", fallback: "Photo", fileExtension: "heic") == "IMG_4480-corrected.heic")
        #expect(ExportFiles.outputName(source: nil, fallback: "Video", fileExtension: "mp4") == "Video-corrected.mp4")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ExportTests-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("job")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: folder.appendingPathComponent("a.jpg"))
        ExportFiles.purge(directory: root)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let made = try ExportFiles.makeFolder()
        #expect(made.path.hasPrefix(ExportFiles.directory.path))
        ExportFiles.remove([made])
        #expect(!FileManager.default.fileExists(atPath: made.path))
    }

    @Test func failuresMapToHumanReasons() {
        #expect(ExportFailure.from(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)) == .noSpace)
        #expect(ExportFailure.from(NSError(domain: "PHPhotosErrorDomain", code: 3311)) == .noAccess)
        let wrapped = NSError(domain: "Outer", code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(ExportFailure.from(wrapped) == .noSpace)
        #expect(ExportFailure.from(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)) == .sourceUnavailable)
        #expect(ExportFailure.noAccess.offersSettings)
        #expect(!ExportFailure.unsupported.offersSettings)
        if case .other = ExportFailure.from(NSError(domain: "X", code: 9)) {} else { Issue.record("expected .other") }
    }
}
