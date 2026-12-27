// Draft app icon concepts for Dive Color Corrector (1024x1024, no alpha) + a contact sheet.
// Usage: swiftc -O tools/app_icon/concepts.swift -o build/icongen && build/icongen build/icons

import AppKit
import CoreGraphics

let size = 1024
let S = CGFloat(size)
let cs = CGColorSpaceCreateDeviceRGB()
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
}
func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * S, y: y * S) }
func newContext(_ w: Int = size, _ h: Int = size) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
}
func linear(_ ctx: CGContext, _ colors: [CGColor], _ from: CGPoint, _ to: CGPoint) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ ctx: CGContext, _ colors: [CGColor], _ center: CGPoint, _ r: CGFloat) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil)!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: r, options: [.drawsAfterEndLocation])
}
func clipped(_ ctx: CGContext, _ path: CGPath, evenOdd: Bool = false, _ body: () -> Void) {
    ctx.saveGState(); ctx.addPath(path)
    if evenOdd { ctx.clip(using: .evenOdd) } else { ctx.clip() }
    body(); ctx.restoreGState()
}
func halfRect(left: Bool, splitX: CGFloat = 0.5) -> CGRect {
    left ? CGRect(x: 0, y: 0, width: splitX * S, height: S) : CGRect(x: splitX * S, y: 0, width: S, height: S)
}
func bubbles(_ ctx: CGContext, _ list: [(CGFloat, CGFloat, CGFloat)], alpha: CGFloat = 0.55) {
    ctx.setStrokeColor(c(255, 255, 255, alpha)); ctx.setLineWidth(S * 0.008)
    for (x, y, r) in list { ctx.strokeEllipse(in: CGRect(x: (x - r) * S, y: (y - r) * S, width: 2 * r * S, height: 2 * r * S)) }
}
// Split handle: white line + round knob with ‹ › arrows.
func splitHandle(_ ctx: CGContext, x: CGFloat, y0: CGFloat, y1: CGFloat, knobY: CGFloat, knobR: CGFloat = 0.055) {
    ctx.setStrokeColor(c(255, 255, 255)); ctx.setLineWidth(S * 0.012)
    ctx.move(to: P(x, y0)); ctx.addLine(to: P(x, y1)); ctx.strokePath()
    ctx.setShadow(offset: .zero, blur: S * 0.02, color: c(0, 0, 0, 0.35))
    ctx.setFillColor(c(255, 255, 255))
    ctx.fillEllipse(in: CGRect(x: (x - knobR) * S, y: (knobY - knobR) * S, width: 2 * knobR * S, height: 2 * knobR * S))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.setFillColor(c(20, 70, 110))
    let a = knobR * 0.42, h = knobR * 0.36
    for dir in [-1.0, 1.0] as [CGFloat] {
        let tip = x + dir * knobR * 0.62, base = x + dir * knobR * 0.18
        ctx.move(to: P(tip, knobY)); ctx.addLine(to: P(base, knobY + h)); ctx.addLine(to: P(base, knobY - h)); ctx.closePath(); ctx.fillPath()
        _ = a
    }
}
let murky: [CGColor] = [c(70, 150, 140), c(25, 95, 105)]          // before: teal cast
let warm: [CGColor] = [c(255, 196, 120), c(240, 110, 80)]          // after: corrected, warm
let clearBlue: [CGColor] = [c(40, 150, 225), c(10, 60, 150)]

// A — diving mask whose glass is split before / after.
func conceptMask(_ ctx: CGContext) {
    linear(ctx, [c(6, 30, 70), c(10, 85, 130), c(30, 160, 190)], P(0, 0), P(0.3, 1))
    bubbles(ctx, [(0.80, 0.86, 0.035), (0.86, 0.78, 0.022), (0.76, 0.76, 0.016)])
    // strap
    ctx.setFillColor(c(15, 25, 35)); ctx.fill(CGRect(x: 0, y: 0.50 * S, width: S, height: 0.07 * S))
    let frame = CGPath(roundedRect: CGRect(x: 0.13 * S, y: 0.29 * S, width: 0.74 * S, height: 0.46 * S),
                       cornerWidth: 0.19 * S, cornerHeight: 0.19 * S, transform: nil)
    let noseOuter = CGMutablePath(); noseOuter.addRect(CGRect(x: 0, y: 0, width: S, height: S))
    noseOuter.addEllipse(in: CGRect(x: 0.40 * S, y: 0.20 * S, width: 0.20 * S, height: 0.22 * S))
    clipped(ctx, noseOuter, evenOdd: true) {
        clipped(ctx, frame) { linear(ctx, [c(40, 48, 58), c(12, 16, 22)], P(0, 0.75), P(0, 0.29)) }
    }
    let glass = CGPath(roundedRect: CGRect(x: 0.17 * S, y: 0.33 * S, width: 0.66 * S, height: 0.38 * S),
                       cornerWidth: 0.15 * S, cornerHeight: 0.15 * S, transform: nil)
    let noseInner = CGMutablePath(); noseInner.addRect(CGRect(x: 0, y: 0, width: S, height: S))
    noseInner.addEllipse(in: CGRect(x: 0.375 * S, y: 0.17 * S, width: 0.25 * S, height: 0.29 * S))
    clipped(ctx, noseInner, evenOdd: true) {
        clipped(ctx, glass) {
            ctx.saveGState(); ctx.clip(to: halfRect(left: true)); linear(ctx, murky, P(0, 0.71), P(0, 0.33)); ctx.restoreGState()
            ctx.saveGState(); ctx.clip(to: halfRect(left: false)); linear(ctx, warm, P(0, 0.71), P(0, 0.33)); ctx.restoreGState()
            // glass highlight
            ctx.setFillColor(c(255, 255, 255, 0.16))
            ctx.move(to: P(0.22, 0.71)); ctx.addLine(to: P(0.40, 0.71)); ctx.addLine(to: P(0.28, 0.33)); ctx.addLine(to: P(0.14, 0.33)); ctx.fillPath()
        }
    }
    splitHandle(ctx, x: 0.5, y0: 0.47, y1: 0.71, knobY: 0.60, knobR: 0.05)
}

// B — camera lens, glass split before / after, play triangle = video.
func conceptLens(_ ctx: CGContext) {
    linear(ctx, [c(4, 22, 55), c(8, 70, 120), c(20, 140, 180)], P(0, 0), P(0.2, 1))
    bubbles(ctx, [(0.84, 0.88, 0.03), (0.89, 0.80, 0.02), (0.15, 0.14, 0.025)])
    let center = P(0.5, 0.5)
    func circle(_ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: center.x - r * S, y: center.y - r * S, width: 2 * r * S, height: 2 * r * S), transform: nil) }
    clipped(ctx, circle(0.38)) { linear(ctx, [c(70, 80, 92), c(18, 22, 30)], P(0.2, 0.9), P(0.8, 0.1)) }
    clipped(ctx, circle(0.335)) { linear(ctx, [c(10, 12, 18), c(40, 46, 56)], P(0.2, 0.9), P(0.8, 0.1)) }
    clipped(ctx, circle(0.29)) {
        ctx.saveGState(); ctx.clip(to: halfRect(left: true)); radial(ctx, murky, P(0.42, 0.58), 0.34 * S); ctx.restoreGState()
        ctx.saveGState(); ctx.clip(to: halfRect(left: false)); radial(ctx, warm, P(0.58, 0.58), 0.34 * S); ctx.restoreGState()
        ctx.setFillColor(c(255, 255, 255, 0.14)); ctx.fillEllipse(in: CGRect(x: 0.30 * S, y: 0.56 * S, width: 0.22 * S, height: 0.14 * S))
    }
    ctx.setStrokeColor(c(255, 255, 255)); ctx.setLineWidth(S * 0.012)
    ctx.move(to: P(0.5, 0.21)); ctx.addLine(to: P(0.5, 0.79)); ctx.strokePath()
    // play triangle
    ctx.setShadow(offset: .zero, blur: S * 0.02, color: c(0, 0, 0, 0.3))
    ctx.setFillColor(c(255, 255, 255, 0.96))
    let t = CGMutablePath()
    t.move(to: P(0.455, 0.585)); t.addLine(to: P(0.455, 0.415)); t.addLine(to: P(0.60, 0.50)); t.closeSubpath()
    ctx.addPath(t); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
}

// C — fish across a before / after split inside camera viewfinder corners.
func conceptFish(_ ctx: CGContext) {
    ctx.saveGState(); ctx.clip(to: halfRect(left: true)); linear(ctx, murky, P(0, 1), P(0, 0)); ctx.restoreGState()
    ctx.saveGState(); ctx.clip(to: halfRect(left: false)); linear(ctx, clearBlue, P(0, 1), P(0, 0)); ctx.restoreGState()
    // light rays on the corrected side
    ctx.saveGState(); ctx.clip(to: halfRect(left: false))
    ctx.setFillColor(c(255, 255, 255, 0.07))
    for (x0, x1) in [(0.56, 0.66), (0.74, 0.80), (0.88, 0.95)] as [(CGFloat, CGFloat)] {
        ctx.move(to: P(x0, 1)); ctx.addLine(to: P(x1, 1)); ctx.addLine(to: P(x1 - 0.12, 0)); ctx.addLine(to: P(x0 - 0.20, 0)); ctx.fillPath()
    }
    ctx.restoreGState()
    let fish = CGMutablePath()
    fish.move(to: P(0.76, 0.50))
    fish.addCurve(to: P(0.50, 0.65), control1: P(0.74, 0.59), control2: P(0.63, 0.65))
    fish.addCurve(to: P(0.32, 0.53), control1: P(0.40, 0.65), control2: P(0.34, 0.59))
    fish.addLine(to: P(0.20, 0.64)); fish.addLine(to: P(0.24, 0.50)); fish.addLine(to: P(0.20, 0.36))
    fish.addLine(to: P(0.32, 0.47))
    fish.addCurve(to: P(0.50, 0.35), control1: P(0.34, 0.41), control2: P(0.40, 0.35))
    fish.addCurve(to: P(0.76, 0.50), control1: P(0.63, 0.35), control2: P(0.74, 0.41))
    fish.closeSubpath()
    clipped(ctx, fish) {
        ctx.saveGState(); ctx.clip(to: halfRect(left: true)); linear(ctx, [c(120, 150, 140), c(70, 105, 105)], P(0, 0.65), P(0, 0.35)); ctx.restoreGState()
        ctx.saveGState(); ctx.clip(to: halfRect(left: false)); linear(ctx, [c(255, 150, 50), c(235, 85, 30)], P(0, 0.65), P(0, 0.35)); ctx.restoreGState()
        for (x, w) in [(0.395, 0.045), (0.60, 0.05)] as [(CGFloat, CGFloat)] {
            ctx.setFillColor(x < 0.5 ? c(190, 205, 200) : c(255, 255, 255))
            ctx.fill(CGRect(x: x * S, y: 0, width: w * S, height: S))
        }
    }
    ctx.setFillColor(c(20, 25, 30)); ctx.fillEllipse(in: CGRect(x: 0.665 * S, y: 0.515 * S, width: 0.036 * S, height: 0.036 * S))
    bubbles(ctx, [(0.82, 0.62, 0.025), (0.86, 0.70, 0.018), (0.83, 0.77, 0.012)], alpha: 0.7)
    // viewfinder corners
    ctx.setStrokeColor(c(255, 255, 255, 0.9)); ctx.setLineWidth(S * 0.018); ctx.setLineCap(.round)
    let m: CGFloat = 0.14, l: CGFloat = 0.09
    for (x, y, dx, dy) in [(m, m, 1, 1), (1 - m, m, -1, 1), (m, 1 - m, 1, -1), (1 - m, 1 - m, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
        ctx.move(to: P(x + dx * l, y)); ctx.addLine(to: P(x, y)); ctx.addLine(to: P(x, y + dy * l)); ctx.strokePath()
    }
    splitHandle(ctx, x: 0.5, y0: 0, y1: 1, knobY: 0.24)
}

// C2 — refined fish concept: bigger clownfish-like fish, haze on the "before" side,
// thicker viewfinder corners and a REC dot (video), bigger split knob.
func fishPath() -> CGPath {
    let f = CGMutablePath()
    f.move(to: P(0.80, 0.50))
    f.addCurve(to: P(0.52, 0.68), control1: P(0.79, 0.61), control2: P(0.66, 0.68))
    f.addCurve(to: P(0.30, 0.54), control1: P(0.41, 0.68), control2: P(0.33, 0.61))
    f.addCurve(to: P(0.16, 0.67), control1: P(0.25, 0.60), control2: P(0.19, 0.67))
    f.addCurve(to: P(0.21, 0.50), control1: P(0.16, 0.60), control2: P(0.18, 0.54))
    f.addCurve(to: P(0.16, 0.33), control1: P(0.18, 0.46), control2: P(0.16, 0.40))
    f.addCurve(to: P(0.30, 0.46), control1: P(0.19, 0.33), control2: P(0.25, 0.40))
    f.addCurve(to: P(0.52, 0.32), control1: P(0.33, 0.39), control2: P(0.41, 0.32))
    f.addCurve(to: P(0.80, 0.50), control1: P(0.66, 0.32), control2: P(0.79, 0.39))
    f.closeSubpath()
    return f
}
func finPath() -> CGPath {
    let d = CGMutablePath()   // dorsal fin
    d.move(to: P(0.40, 0.655))
    d.addCurve(to: P(0.56, 0.76), control1: P(0.43, 0.74), control2: P(0.50, 0.78))
    d.addCurve(to: P(0.64, 0.66), control1: P(0.62, 0.75), control2: P(0.64, 0.70))
    d.closeSubpath()
    return d
}
func conceptFishRefined(_ ctx: CGContext, corners: Bool, dark: Bool = false) {
    let k: CGFloat = dark ? 0.45 : 1
    ctx.saveGState(); ctx.clip(to: halfRect(left: true)); linear(ctx, [c(95 * k, 150 * k, 130 * k), c(35 * k, 95 * k, 95 * k)], P(0, 1), P(0, 0)); ctx.restoreGState()
    ctx.saveGState(); ctx.clip(to: halfRect(left: false)); linear(ctx, [c(45 * k, 165 * k, 235 * k), c(12 * k, 70 * k, 165 * k)], P(0, 1), P(0, 0))
    ctx.setFillColor(c(255, 255, 255, 0.08))
    for (x0, x1) in [(0.58, 0.68), (0.78, 0.84), (0.92, 0.98)] as [(CGFloat, CGFloat)] {
        ctx.move(to: P(x0, 1)); ctx.addLine(to: P(x1, 1)); ctx.addLine(to: P(x1 - 0.14, 0)); ctx.addLine(to: P(x0 - 0.22, 0)); ctx.fillPath()
    }
    ctx.restoreGState()
    let body = CGMutablePath(); body.addPath(fishPath()); body.addPath(finPath())
    let outline = c(25, 30, 35)
    func paintFish(before: Bool) {
        clipped(ctx, body) {
            if before { linear(ctx, [c(150, 165, 140), c(95, 120, 110)], P(0, 0.70), P(0, 0.32)) }
            else { linear(ctx, [c(255, 165, 60), c(240, 90, 25)], P(0, 0.70), P(0, 0.32)) }
            for (x, w) in [(0.43, 0.06), (0.63, 0.055)] as [(CGFloat, CGFloat)] {
                let band = CGRect(x: x * S, y: 0, width: w * S, height: S)
                ctx.setFillColor(before ? c(195, 205, 195) : c(255, 255, 255)); ctx.fill(band)
                ctx.setStrokeColor(before ? c(70, 85, 80) : outline); ctx.setLineWidth(S * 0.010); ctx.stroke(band)
            }
        }
        ctx.addPath(body); ctx.setStrokeColor(before ? c(60, 80, 75) : outline); ctx.setLineWidth(S * 0.012); ctx.setLineJoin(.round); ctx.strokePath()
    }
    ctx.saveGState(); ctx.clip(to: halfRect(left: true)); paintFish(before: true)
    ctx.setFillColor(c(200, 230, 210, 0.14)); ctx.fill(halfRect(left: true)); ctx.restoreGState()   // haze
    ctx.saveGState(); ctx.clip(to: halfRect(left: false)); paintFish(before: false); ctx.restoreGState()
    // pectoral fin + eye (after side)
    ctx.saveGState(); ctx.translateBy(x: 0.60 * S, y: 0.45 * S); ctx.rotate(by: -0.6)
    ctx.setFillColor(c(250, 120, 40)); ctx.setStrokeColor(outline); ctx.setLineWidth(S * 0.009)
    let fin = CGRect(x: -0.05 * S, y: -0.025 * S, width: 0.10 * S, height: 0.05 * S)
    ctx.fillEllipse(in: fin); ctx.strokeEllipse(in: fin); ctx.restoreGState()
    ctx.setFillColor(c(255, 255, 255)); ctx.fillEllipse(in: CGRect(x: 0.695 * S, y: 0.515 * S, width: 0.052 * S, height: 0.052 * S))
    ctx.setFillColor(c(20, 25, 30)); ctx.fillEllipse(in: CGRect(x: 0.708 * S, y: 0.524 * S, width: 0.032 * S, height: 0.032 * S))
    bubbles(ctx, [(0.86, 0.60, 0.03), (0.89, 0.69, 0.022), (0.865, 0.765, 0.015)], alpha: 0.75)
    if corners {
        ctx.setStrokeColor(c(255, 255, 255, 0.95)); ctx.setLineWidth(S * 0.024); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let m: CGFloat = 0.12, l: CGFloat = 0.08
        for (x, y, dx, dy) in [(m, m, 1, 1), (1 - m, m, -1, 1), (m, 1 - m, 1, -1), (1 - m, 1 - m, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            ctx.move(to: P(x + dx * l, y)); ctx.addLine(to: P(x, y)); ctx.addLine(to: P(x, y + dy * l)); ctx.strokePath()
        }
    }
    // REC dot (video)
    ctx.setShadow(offset: .zero, blur: S * 0.012, color: c(0, 0, 0, 0.3))
    ctx.setFillColor(c(255, 59, 48)); ctx.fillEllipse(in: CGRect(x: 0.175 * S, y: 0.775 * S, width: 0.05 * S, height: 0.05 * S))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    splitHandle(ctx, x: 0.5, y0: 0, y1: 1, knobY: 0.205, knobR: 0.065)
}

let concepts: [(String, (CGContext) -> Void)] = CommandLine.arguments.contains("--all")
    ? [("A-mask", conceptMask), ("B-lens", conceptLens), ("C-fish", conceptFish)]
    : [("C-fish", conceptFish), ("C2-corners", { conceptFishRefined($0, corners: true) }), ("C3-clean", { conceptFishRefined($0, corners: false) })]
if CommandLine.arguments.contains("--launch") {
    // Launch screen (S01): the icon as a rounded tile with transparent corners, 120 pt at @1x/@2x/@3x.
    let dir = URL(fileURLWithPath: CommandLine.arguments[CommandLine.arguments.count - 1])
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let icon = newContext(); conceptFishRefined(icon, corners: true)
    let image = icon.makeImage()!
    for scale in [1, 2, 3] {
        let px = 120 * scale
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let rect = CGRect(x: 0, y: 0, width: px, height: px)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: CGFloat(px) * 0.2237, cornerHeight: CGFloat(px) * 0.2237, transform: nil))
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        let name = scale == 1 ? "LaunchLogo.png" : "LaunchLogo@\(scale)x.png"
        try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
    }
    print("wrote \(dir.path)"); exit(0)
}
if CommandLine.arguments.contains("--final") {
    // App icon: light, dark and tinted (grayscale) 1024 px variants for AppIcon.appiconset.
    let dir = URL(fileURLWithPath: CommandLine.arguments[CommandLine.arguments.count - 1])
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func write(_ img: CGImage, _ name: String) {
        try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
    }
    let light = newContext(); conceptFishRefined(light, corners: true); write(light.makeImage()!, "AppIcon.png")
    let dark = newContext(); conceptFishRefined(dark, corners: true, dark: true); write(dark.makeImage()!, "AppIcon-dark.png")
    let gray = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    gray.draw(light.makeImage()!, in: CGRect(x: 0, y: 0, width: S, height: S)); write(gray.makeImage()!, "AppIcon-tinted.png")
    print("wrote \(dir.path)"); exit(0)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/icons")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
func save(_ img: CGImage, _ name: String) {
    let rep = NSBitmapImageRep(cgImage: img)
    try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(name))
}
var images: [CGImage] = []
for (name, draw) in concepts {
    let ctx = newContext(); draw(ctx)
    let img = ctx.makeImage()!; images.append(img); save(img, "\(name).png")
}
// Contact sheet: big (masked to iOS squircle-ish rounded rect) + home-screen size + small.
let cell = 400, pad = 40, sheetW = pad + concepts.count * (cell + pad), sheetH = 640
let sheet = newContext(sheetW, sheetH)
sheet.setFillColor(c(242, 242, 247)); sheet.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))
sheet.interpolationQuality = .high
for (i, img) in images.enumerated() {
    let x = CGFloat(pad + i * (cell + pad))
    for (side, y) in [(CGFloat(cell), CGFloat(200)), (120, 50), (60, 50)] as [(CGFloat, CGFloat)] {
        let dx = side == 60 ? x + 160 : x
        let r = CGRect(x: dx, y: y, width: side, height: side)
        sheet.saveGState()
        sheet.addPath(CGPath(roundedRect: r, cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil)); sheet.clip()
        sheet.draw(img, in: r); sheet.restoreGState()
    }
}
save(sheet.makeImage()!, "sheet.png")
print("wrote \(outDir.path)")
