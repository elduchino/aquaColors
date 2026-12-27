import SwiftUI
import UIKit

// MARK: Флаги

enum DesignFlags {
    /// Фирменное движение split. Debug: `-AQUA_NO_REVEAL 1` выключает (UI-тесты не ждут анимацию).
    static var revealEnabled: Bool {
        #if DEBUG
        !UserDefaults.standard.bool(forKey: "AQUA_NO_REVEAL")
        #else
        true
        #endif
    }
}

// MARK: Метка на кадре

/// Метка радиуса 6 поверх кадра: точка «до / после», значок или только текст. Фон — полупрозрачный чёрный,
/// читается и на светлом песке, и на тёмной воде.
struct FrameTag: View {
    let text: Text
    var dot: Color?
    var systemImage: String?
    var iconColor: Color = .white

    var body: some View {
        HStack(spacing: 6) {
            if let dot { Circle().fill(dot).frame(width: 8, height: 8) }
            if let systemImage {
                Image(systemName: systemImage).font(.caption.weight(.semibold)).foregroundStyle(iconColor)
            }
            text.font(Typography.caption).foregroundStyle(.white).lineLimit(2)
        }
        .padding(.horizontal, Spacing.xs)
        .padding(.vertical, 5)
        .frame(minHeight: 26)
        .background(RoundedRectangle(cornerRadius: Radius.tag).fill(Color.black.opacity(0.6)))
        // Метка не должна закрывать кадр на крупном шрифте.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

// MARK: Ручка split

/// Фирменная ручка «◀ ▶» с иконки: белый круг, два треугольника Deep.
struct SplitKnob: View {
    var size: CGFloat = Size.splitKnob

    var body: some View {
        ZStack {
            Circle().fill(.white).shadow(color: .black.opacity(0.35), radius: 4, y: 1)
            HStack(spacing: size * 0.08) {
                SplitArrow(pointsLeft: true).fill(Palette.deep).frame(width: size * 0.2, height: size * 0.28)
                SplitArrow(pointsLeft: false).fill(Palette.deep).frame(width: size * 0.2, height: size * 0.28)
            }
        }
        .frame(width: size, height: size)
    }

    /// Та же ручка картинкой — для UIKit-холстов (`SplitHandleView`).
    @MainActor static func image(size: CGFloat = Size.splitKnob) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let pad: CGFloat = 6
        let canvas = CGSize(width: size + pad * 2, height: size + pad * 2)
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            let cg = context.cgContext
            let rect = CGRect(x: pad, y: pad, width: size, height: size)
            cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 6, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            cg.setFillColor(UIColor.white.cgColor)
            cg.fillEllipse(in: rect)
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            cg.setFillColor(UIColor(hex: 0x0B2433).cgColor)
            let w = size * 0.2, h = size * 0.28, gap = size * 0.08
            let y = rect.midY - h / 2
            let left = CGRect(x: rect.midX - gap / 2 - w, y: y, width: w, height: h)
            let right = CGRect(x: rect.midX + gap / 2, y: y, width: w, height: h)
            for (r, pointsLeft) in [(left, true), (right, false)] {
                cg.addPath(SplitArrow(pointsLeft: pointsLeft).path(in: r).cgPath)
                cg.fillPath()
            }
        }
    }
}

struct SplitArrow: Shape {
    let pointsLeft: Bool

    func path(in r: CGRect) -> Path {
        var p = Path()
        if pointsLeft {
            p.move(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        }
        p.closeSubpath()
        return p
    }
}

/// Картинка «до / после» с линией split (S02, S04 / S17): слева оригинал, справа результат. При первом появлении
/// линия один раз выходит из правого края и останавливается посередине («проявление»), с Reduce Motion — сразу
/// посередине.
struct SplitPicture: View {
    let original: UIImage?
    let result: UIImage?
    var reveals = true

    @State private var fraction: CGFloat = 1
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let x = w * fraction
            ZStack(alignment: .topLeading) {
                picture(result, w: w, h: h)
                picture(original, w: w, h: h)
                    .mask(alignment: .leading) { Rectangle().frame(width: max(0, x)) }
                if original != nil, result != nil {
                    Rectangle().fill(.white).frame(width: Line.split, height: h)
                        .shadow(color: .black.opacity(0.35), radius: 2)
                        .offset(x: x - Line.split / 2)
                    SplitKnob().offset(x: x - Size.splitKnob / 2, y: h * 0.62 - Size.splitKnob / 2)
                }
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .accessibilityHidden(true)
        .onChange(of: original != nil && result != nil, initial: true) { _, ready in
            guard ready, !revealed else { return }
            revealed = true
            if reveals, !reduceMotion, DesignFlags.revealEnabled {
                fraction = 1
                withAnimation(.easeInOut(duration: Motion.reveal).delay(0.3)) { fraction = 0.5 }
            } else {
                fraction = 0.5
            }
        }
    }

    @ViewBuilder
    private func picture(_ image: UIImage?, w: CGFloat, h: CGFloat) -> some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill().frame(width: w, height: h).clipped()
        } else {
            Palette.surface.frame(width: w, height: h).overlay(ProgressView().tint(Palette.ink2))
        }
    }
}

// MARK: Выбор

/// Отметка выбора в галерее: пустой круг с белым контуром; выбран — Clownfish с галочкой Deep.
struct SelectionMark: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            if isSelected {
                Circle().fill(Palette.accent)
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.onAccent)
            } else {
                Circle().fill(Color.black.opacity(0.3))
                Circle().strokeBorder(.white, lineWidth: Line.outline)
            }
        }
        .frame(width: 26, height: 26)
        .shadow(color: .black.opacity(0.25), radius: 2)
    }
}

/// Галочка выбранной строки списка (настройки, пресеты, экспорт).
struct CheckMark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.body.weight(.bold))
            .foregroundStyle(Palette.accent)
            .accessibilityHidden(true)
    }
}

// MARK: Прогресс

/// Полоса прогресса. `spectrum` — анализ (цвет «возвращается»), иначе — основной цвет на приподнятом.
struct ProgressBar: View {
    let value: Double
    var height: CGFloat = 6
    var spectrum = false
    var track: Color = Palette.raised
    var fill: Color = Palette.ink

    var body: some View {
        GeometryReader { proxy in
            let v = CGFloat(min(max(value, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                if spectrum {
                    Capsule().fill(LinearGradient(colors: Palette.spectrum, startPoint: .leading, endPoint: .trailing))
                        .mask(alignment: .leading) { Capsule().frame(width: proxy.size.width * v) }
                } else {
                    Capsule().fill(fill).frame(width: proxy.size.width * v)
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: Пустые состояния

/// Уголки видоискателя с иконки — рамка глифа пустых состояний.
struct ViewfinderCorners: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let l = r.width * 0.22
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0),
                               (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
            p.move(to: CGPoint(x: x + dx * l, y: y))
            p.addLine(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x, y: y + dy * l))
        }
        return p
    }
}

/// Пустое состояние и ошибка: глиф в уголках видоискателя, заголовок Barlow, одна фраза «что делать», действия.
/// Выравнивание — по левому краю.
struct EmptyStateView<Action: View>: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    @ViewBuilder let action: () -> Action

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s) {
                ZStack {
                    ViewfinderCorners()
                        .stroke(Palette.ink2, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    Image(systemName: systemImage)
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(Palette.ink)
                }
                .frame(width: 64, height: 64)
                .padding(.bottom, Spacing.xs)
                .accessibilityHidden(true)
                Text(title)
                    .font(Typography.display(28))
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: Spacing.xs) { action() }
                    .padding(.top, Spacing.m)
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.horizontal, Spacing.l)
            .padding(.top, 72)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: Списки и листы

/// Списки оболочки (S11, S12, S13, S16, S18): фон темы, группы Slate / Deep 2, заголовки групп — sentence case,
/// полужирные, основной цвет; галочки и переключатели — Clownfish.
struct ShellListStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .listRowBackground(Palette.surface)
            .tint(Palette.ink)
            .foregroundStyle(Palette.ink)
    }
}

/// Заголовок группы списка.
struct GroupHeader: View {
    let title: Text

    init(_ key: LocalizedStringKey) { title = Text(key) }
    init(verbatim: String) { title = Text(verbatim: verbatim) }

    var body: some View {
        title
            .font(Typography.groupHeader)
            .foregroundStyle(Palette.ink)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func shellList() -> some View { modifier(ShellListStyle()) }

    /// Фон строки группы списка.
    func shellRow() -> some View { listRowBackground(Palette.surface) }

    /// Фон листа: тема оболочки (iOS 26 — системное стекло листа сверху, группы внутри непрозрачные).
    func shellSheet() -> some View {
        presentationBackground(Palette.background)
    }
}
