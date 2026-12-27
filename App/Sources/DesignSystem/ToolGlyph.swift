import AquaEngine
import SwiftUI

/// Свои глифы инструментов (Magic Wand + 11, docs/design/plan.md, раздел 5): сетка 24, линия 1.75, скруглённые
/// концы — в духе SF Symbols. Смысл глифа — что инструмент делает с кадром. Рисуются `Canvas` цветом
/// `foregroundStyle` (тонируются как символы), размер — `size`, толщина линии масштабируется вместе с ним.
/// При Bold Text линии толще (×1.4), а там, где детали слились бы, раздвинуты.
struct ToolGlyph: View {
    let slot: ToolSlot
    var size: CGFloat = 24

    @Environment(\.legibilityWeight) private var legibilityWeight

    var body: some View {
        let bold = legibilityWeight == .bold
        return Canvas { ctx, canvasSize in
            let k = canvasSize.width / 24
            ctx.scaleBy(x: k, y: k)
            Self.draw(slot, bold: bold, in: &ctx)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    private static func draw(_ slot: ToolSlot, bold: Bool, in ctx: inout GraphicsContext) {
        let weight: CGFloat = bold ? 1.4 : 1
        let style = StrokeStyle(lineWidth: 1.75 * weight, lineCap: .round, lineJoin: .round)
        let ink = GraphicsContext.Shading.foreground
        func stroke(_ path: Path, _ c: GraphicsContext) { c.stroke(path, with: ink, style: style) }
        func fill(_ path: Path, _ c: GraphicsContext) { c.fill(path, with: ink) }
        let center = CGPoint(x: 12, y: 12)
        let circle = Path(ellipseIn: CGRect(x: 4, y: 4, width: 16, height: 16))

        let tool: Tool
        switch slot {
        case .magicWand:
            var wand = Path()
            wand.move(to: CGPoint(x: 4.5, y: 19.5))
            wand.addLine(to: CGPoint(x: 14, y: 10))
            stroke(wand, ctx)
            // Одна крупная четырёхлучевая искра и две мелкие.
            let s = CGPoint(x: 17.5, y: 6.5)
            var spark = Path()
            spark.move(to: CGPoint(x: s.x, y: s.y - 4))
            spark.addQuadCurve(to: CGPoint(x: s.x + 4, y: s.y), control: CGPoint(x: s.x + 0.6, y: s.y - 0.6))
            spark.addQuadCurve(to: CGPoint(x: s.x, y: s.y + 4), control: CGPoint(x: s.x + 0.6, y: s.y + 0.6))
            spark.addQuadCurve(to: CGPoint(x: s.x - 4, y: s.y), control: CGPoint(x: s.x - 0.6, y: s.y + 0.6))
            spark.addQuadCurve(to: CGPoint(x: s.x, y: s.y - 4), control: CGPoint(x: s.x - 0.6, y: s.y - 0.6))
            fill(spark, ctx)
            fill(Path(ellipseIn: CGRect(x: 7, y: 4, width: 2.4, height: 2.4)), ctx)
            fill(Path(ellipseIn: CGRect(x: 18, y: 14.5, width: 2, height: 2)), ctx)
            return
        case .tool(let t):
            tool = t
        }

        switch tool {
        case .colorCorrection:
            // Кадр, разрезанный линией split: справа — «вернувшийся» цвет.
            let frame = Path(roundedRect: CGRect(x: 3.5, y: 5.5, width: 17, height: 13), cornerRadius: 3)
            stroke(frame, ctx)
            var right = ctx
            right.clip(to: frame)
            fill(Path(CGRect(x: 12, y: 0, width: 12, height: 24)), right)
            var line = Path()
            line.move(to: CGPoint(x: 12, y: 2.5))
            line.addLine(to: CGPoint(x: 12, y: 21.5))
            stroke(line, ctx)
        case .saturation:
            var drop = Path()
            drop.move(to: CGPoint(x: 12, y: 3.5))
            drop.addCurve(to: CGPoint(x: 12, y: 20.5), control1: CGPoint(x: 6, y: 10), control2: CGPoint(x: 3, y: 20.5))
            drop.addCurve(to: CGPoint(x: 12, y: 3.5), control1: CGPoint(x: 21, y: 20.5), control2: CGPoint(x: 18, y: 10))
            stroke(drop, ctx)
            var lower = ctx
            lower.clip(to: drop)
            fill(Path(CGRect(x: 0, y: 13, width: 24, height: 11)), lower)
        case .hue:
            var arc = Path()
            arc.addArc(center: center, radius: 7.5, startAngle: .degrees(-60), endAngle: .degrees(250), clockwise: false)
            stroke(arc, ctx)
            var head = Path()
            head.move(to: CGPoint(x: 15.2, y: 3.2))
            head.addLine(to: CGPoint(x: 16.2, y: 6.9))
            head.addLine(to: CGPoint(x: 12.4, y: 7.6))
            stroke(head, ctx)
            fill(Path(ellipseIn: CGRect(x: 10, y: 10, width: 4, height: 4)), ctx)
        case .brightness:
            stroke(Path(ellipseIn: CGRect(x: 8, y: 8, width: 8, height: 8)), ctx)
            for i in 0..<8 {
                let a = Double(i) * .pi / 4
                var ray = Path()
                let inner = bold ? 7.4 : 6.8, outer = bold ? 9.7 : 9.3
                ray.move(to: CGPoint(x: 12 + cos(a) * inner, y: 12 + sin(a) * inner))
                ray.addLine(to: CGPoint(x: 12 + cos(a) * outer, y: 12 + sin(a) * outer))
                stroke(ray, ctx)
            }
        case .sharpness:
            var diamond = Path()
            diamond.move(to: CGPoint(x: 12, y: 3))
            diamond.addLine(to: CGPoint(x: 20, y: 12))
            diamond.addLine(to: CGPoint(x: 12, y: 21))
            diamond.addLine(to: CGPoint(x: 4, y: 12))
            diamond.closeSubpath()
            stroke(diamond, ctx)
            var facet = Path()
            facet.move(to: CGPoint(x: 12, y: 3))
            facet.addLine(to: CGPoint(x: 20, y: 12))
            facet.addLine(to: CGPoint(x: 12, y: 21))
            facet.closeSubpath()
            fill(facet, ctx)
        case .contrast:
            stroke(circle, ctx)
            var half = Path()
            half.move(to: CGPoint(x: 12, y: 4))
            half.addArc(center: center, radius: 8, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
            half.closeSubpath()
            fill(half, ctx)
        case .exposure:
            stroke(Path(roundedRect: CGRect(x: 4, y: 4, width: 16, height: 16), cornerRadius: 3.5), ctx)
            var diagonal = Path()
            diagonal.move(to: CGPoint(x: 19, y: 5))
            diagonal.addLine(to: CGPoint(x: 5, y: 19))
            stroke(diagonal, ctx)
            // Толстые знаки — меньше и дальше от рамки и диагонали.
            let c: CGFloat = bold ? 9.1 : 8.75, arm: CGFloat = bold ? 1.7 : 2.25
            var plus = Path()
            plus.move(to: CGPoint(x: c - arm, y: bold ? c : 9))
            plus.addLine(to: CGPoint(x: c + arm, y: bold ? c : 9))
            plus.move(to: CGPoint(x: c, y: (bold ? c : 9) - arm))
            plus.addLine(to: CGPoint(x: c, y: (bold ? c : 9) + arm))
            stroke(plus, ctx)
            var minus = Path()
            minus.move(to: CGPoint(x: bold ? 13.4 : 13, y: bold ? 15.2 : 15.5))
            minus.addLine(to: CGPoint(x: bold ? 16.8 : 17.5, y: bold ? 15.2 : 15.5))
            stroke(minus, ctx)
        case .highlights, .shadows:
            stroke(circle, ctx)
            var hatched = ctx
            hatched.clip(to: circle)
            let top = tool == .highlights
            // При Bold Text штрихов меньше: четыре толстых слились бы в заливку.
            let rows: [Double] = bold ? (top ? [7.0, 9.3] : [14.7, 17.0])
                : (0..<4).map { (top ? 6.0 : 12.8) + Double($0) * 2.2 }
            for y in rows {
                var hatch = Path()
                hatch.move(to: CGPoint(x: 3, y: y))
                hatch.addLine(to: CGPoint(x: 21, y: y))
                hatched.stroke(hatch, with: ink, style: StrokeStyle(lineWidth: bold ? 1.5 : 1.2, lineCap: .round))
            }
            var middle = Path()
            middle.move(to: CGPoint(x: 4, y: 12))
            middle.addLine(to: CGPoint(x: 20, y: 12))
            stroke(middle, ctx)
        case .blackPoint:
            stroke(circle, ctx)
            fill(Path(ellipseIn: CGRect(x: 8.5, y: 8.5, width: 7, height: 7)), ctx)
        case .vignette:
            let frame = Path(roundedRect: CGRect(x: 3, y: 5, width: 18, height: 14), cornerRadius: 3)
            stroke(frame, ctx)
            var corners = ctx
            corners.clip(to: frame)
            corners.opacity = 0.85
            var outside = Path(CGRect(x: 0, y: 0, width: 24, height: 24))
            outside.addEllipse(in: CGRect(x: 5.5, y: 7, width: 13, height: 10))
            corners.fill(outside, with: ink, style: FillStyle(eoFill: true))
        }
    }
}
