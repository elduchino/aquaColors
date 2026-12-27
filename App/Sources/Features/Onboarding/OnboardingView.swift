import SwiftUI

/// S02 Онбординг: 3 слайда (свайп, точки), Continue внизу, Skip справа сверху. Картинки — рендер примеров тем же
/// движком (`ExampleArt`): фото «до / после», кадр видео со split и ползунком, три стартовых пресета на одном кадре.
/// Тексты — дословно из ТЗ.
struct OnboardingView: View {
    let onFinish: () -> Void

    @State private var page = 0
    @State private var art = ExampleArt.shared

    private static let pageCount = 3

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                slide(title: "onboarding.1.title", text: "onboarding.1.text") { photoArt }.tag(0)
                slide(title: "onboarding.2.title", text: "onboarding.2.text") { videoArt }.tag(1)
                slide(title: "onboarding.3.title", text: "onboarding.3.text") { presetsArt }.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea(edges: .top)
            .accessibilityIdentifier("onboarding.pages")
            dots
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.m)
            Button {
                if page < Self.pageCount - 1 {
                    withAnimation { page += 1 }
                } else {
                    onFinish()
                }
            } label: {
                Text("onboarding.continue")
            }
            .buttonStyle(.primary)
            .padding(.horizontal, Spacing.l)
            .padding(.bottom, Spacing.m)
            .accessibilityIdentifier("onboarding.continue")
        }
        .overlay(alignment: .topTrailing) {
            // Skip — поверх картинки, белым с тенью: читается на воде.
            Button("onboarding.skip", action: onFinish)
                .buttonStyle(.text(.white))
                .shadow(color: .black.opacity(0.5), radius: 3)
                .padding(.trailing, Spacing.s)
                .accessibilityIdentifier("onboarding.skip")
        }
        .background(Palette.background)
        .onAppear { art.prepare() }
    }

    /// Точки: активная — капсула Clownfish (цвет не единственное отличие — форма тоже).
    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(0..<Self.pageCount, id: \.self) { index in
                Capsule()
                    .fill(index == page ? Palette.accent : Palette.ink2.opacity(0.4))
                    .frame(width: index == page ? 22 : 8, height: 8)
            }
        }
        .animation(Motion.response, value: page)
        .accessibilityElement()
        .accessibilityLabel(Text("onboarding.page \(page + 1) \(Self.pageCount)"))
        .accessibilityIdentifier("onboarding.dots")
    }

    /// Кадр во всю ширину от края до края, текст по левому краю.
    private func slide<Art: View>(title: LocalizedStringKey, text: LocalizedStringKey, @ViewBuilder art: () -> Art) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            art()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .padding(.bottom, Spacing.m)
            Text(title)
                .font(Typography.display())
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Spacing.l)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(Typography.callout)
                .lineSpacing(3)
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Spacing.l)
        }
    }

    private func picture(_ image: UIImage?) -> some View {
        GeometryReader { proxy in
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Palette.surface.overlay(ProgressView().tint(Palette.ink2))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    /// Слайд 1: фирменное «проявление» — линия split один раз проходит справа налево.
    private var photoArt: some View {
        SplitPicture(original: art.photoOriginal, result: art.photoResult)
    }

    /// Кадр видео-примера split пополам, ручка split и полоса воспроизведения.
    private var videoArt: some View {
        picture(art.videoSplit)
            .overlay {
                SplitKnob()
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "play.fill")
                    Capsule().fill(.white.opacity(0.4)).frame(height: 4)
                        .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 70, height: 4) }
                }
                .foregroundStyle(.white)
                .padding(Spacing.s)
                .background(.black.opacity(0.4))
            }
    }

    /// Три стартовых пресета на одном кадре.
    private var presetsArt: some View {
        VStack(spacing: 2) {
            ForEach(Array(StarterPresets.all.enumerated()), id: \.offset) { index, preset in
                ZStack(alignment: .bottomLeading) {
                    picture(index < art.presetThumbnails.count ? art.presetThumbnails[index] : nil)
                    FrameTag(text: Text(verbatim: preset.name))
                        .padding(Spacing.s)
                }
            }
        }
    }
}
