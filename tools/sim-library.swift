// Заполнение медиатеки симулятора синтетическими «подводными» JPEG (замер галереи на ~1000 файлов).
// swift tools/sim-library.swift build/sim-library 1000 && xcrun simctl addmedia booted build/sim-library/*.jpg
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
// Синтетические «подводные» кадры для заполнения библиотеки симулятора.
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let count = Int(CommandLine.arguments[2])!
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
var rng = SystemRandomNumberGenerator()
for i in 0..<count {
    let w = 1200, h = 900
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let g = Double.random(in: 0.35...0.75, using: &rng), b = Double.random(in: 0.45...0.9, using: &rng)
    let colors = [CGColor(red: 0.05, green: g, blue: b, alpha: 1), CGColor(red: 0.02, green: g * 0.4, blue: b * 0.5, alpha: 1)] as CFArray
    let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
    for _ in 0..<12 {
        let r = Double.random(in: 20...140, using: &rng)
        ctx.setFillColor(CGColor(red: Double.random(in: 0.2...0.6, using: &rng), green: Double.random(in: 0.3...0.7, using: &rng), blue: Double.random(in: 0.3...0.7, using: &rng), alpha: 1))
        ctx.fillEllipse(in: CGRect(x: Double.random(in: 0...Double(w), using: &rng), y: Double.random(in: 0...Double(h) * 0.5, using: &rng), width: r * 1.6, height: r))
    }
    let url = out.appendingPathComponent(String(format: "synthetic-%04d.jpg", i))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 3600)
    let fmt = DateFormatter(); fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
    let props: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: fmt.string(from: date)], kCGImageDestinationLossyCompressionQuality: 0.7]
    CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
    CGImageDestinationFinalize(dest)
}
print("done \(count)")
