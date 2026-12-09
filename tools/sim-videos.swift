// Короткие синтетические «подводные» ролики для медиатеки симулятора (UI-тест S09, замер памяти редактора видео).
// swift tools/sim-videos.swift build/sim-videos 10 && xcrun simctl addmedia booted build/sim-videos/*.mp4
// Ролик: 1920×1080, 30 кадр/с, 4 с, H.264, сине-зелёный градиент с плывущими «рыбами», звук — синус 440 Гц.
// Дата съёмки — время запуска: в галерее ролики оказываются сверху.
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let count = Int(CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "1")!
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let width = 1920, height = 1080, fps: Int32 = 30, seconds = 4.0
let space = CGColorSpace(name: CGColorSpace.itur_709)!

final class Box: @unchecked Sendable {
    let video: AVAssetWriterInput
    let audio: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let tint: Double
    var frame = 0
    var sample = 0
    var format: CMAudioFormatDescription?
    init(video: AVAssetWriterInput, audio: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor, tint: Double) {
        self.video = video; self.audio = audio; self.adaptor = adaptor; self.tint = tint
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    }

    func nextFrame() -> (CVPixelBuffer, CMTime)? {
        let total = Int(seconds * Double(fps))
        guard frame < total, let pool = adaptor.pixelBufferPool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let g = 0.45 + 0.25 * tint, b = 0.75 - 0.2 * tint
        let colors = [CGColor(red: 0.04, green: g, blue: b, alpha: 1), CGColor(red: 0.01, green: g * 0.35, blue: b * 0.45, alpha: 1)] as CFArray
        ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!,
                               start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
        let t = Double(frame) / Double(fps)
        for k in 0..<6 {
            let x = (Double(k) * 330 + t * 120 * (k.isMultiple(of: 2) ? 1 : -1)).truncatingRemainder(dividingBy: Double(width) + 200) - 100
            let y = 160 + Double(k) * 130 + 20 * sin(t * 2 + Double(k))
            ctx.setFillColor(CGColor(red: 0.55 - 0.05 * Double(k), green: 0.42, blue: 0.3 + 0.05 * Double(k), alpha: 1))
            ctx.fillEllipse(in: CGRect(x: x < -100 ? x + Double(width) + 200 : x, y: y, width: 180, height: 80))
        }
        ctx.setFillColor(CGColor(red: 0.6, green: 0.55, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 120))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        defer { frame += 1 }
        return (buffer, CMTime(value: CMTimeValue(frame), timescale: fps))
    }

    func nextAudio() -> CMSampleBuffer? {
        let total = Int(seconds * 44_100)
        guard sample < total else { return nil }
        let n = min(total - sample, 4_410)
        var samples = [Int16](repeating: 0, count: n * 2)
        for k in 0..<n {
            let v = Int16(6000 * sin(2 * Double.pi * 440 * Double(sample + k) / 44_100))
            samples[2 * k] = v
            samples[2 * k + 1] = v
        }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 4, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: n * 4, flags: 0, blockBufferOut: &block)
        samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: n * 4) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: n,
            presentationTimeStamp: CMTime(value: CMTimeValue(sample), timescale: 44_100), packetDescriptions: nil, sampleBufferOut: &buffer)
        sample += n
        return buffer
    }
}

let now = Date()
for i in 0..<count {
    let url = out.appendingPathComponent(String(format: "dive-%02d.mp4", i))
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let date = AVMutableMetadataItem()
    date.identifier = .commonIdentifierCreationDate
    date.value = ISO8601DateFormatter().string(from: now.addingTimeInterval(Double(i) * 60)) as NSString
    writer.metadata = [date]
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
    ])
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(video)
    writer.add(audio)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let box = Box(video: video, audio: audio, adaptor: adaptor, tint: Double(i) / Double(max(count - 1, 1)))
    let group = DispatchGroup()
    group.enter()
    group.enter()
    video.requestMediaDataWhenReady(on: DispatchQueue(label: "video")) {
        while box.video.isReadyForMoreMediaData {
            guard let (buffer, time) = box.nextFrame() else { box.video.markAsFinished(); group.leave(); return }
            box.adaptor.append(buffer, withPresentationTime: time)
        }
    }
    audio.requestMediaDataWhenReady(on: DispatchQueue(label: "audio")) {
        while box.audio.isReadyForMoreMediaData {
            guard let sample = box.nextAudio() else { box.audio.markAsFinished(); group.leave(); return }
            box.audio.append(sample)
        }
    }
    group.wait()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    print(url.lastPathComponent, writer.status == .completed ? "ok" : "failed \(String(describing: writer.error))")
}
