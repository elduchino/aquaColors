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
            HStack {
                Spacer()
                Button("onboarding.skip", action: onFinish)
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.trailing, 16)
                    .accessibilityIdentifier("onboarding.skip")
            }
            TabView(selection: $page) {
                slide(title: "onboarding.1.title", text: "onboarding.1.text") { photoArt }.tag(0)
                slide(title: "onboarding.2.title", text: "onboarding.2.text") { videoArt }.tag(1)
                slide(title: "onboarding.3.title", text: "onboarding.3.text") { presetsArt }.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .accessibilityIdentifier("onboarding.pages")
            dots
                .padding(.vertical, 12)
            Button {
                if page < Self.pageCount - 1 {
                    withAnimation { page += 1 }
                } else {
                    onFinish()
                }
            } label: {
                Text("onboarding.continue").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
            .accessibilityIdentifier("onboarding.continue")
        }
        .background(Color(.systemBackground))
        .onAppear { art.prepare() }
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(0..<Self.pageCount, id: \.self) { index in
                Circle()
                    .fill(index == page ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("onboarding.page \(page + 1) \(Self.pageCount)"))
        .accessibilityIdentifier("onboarding.dots")
    }

    private func slide<Art: View>(title: LocalizedStringKey, text: LocalizedStringKey, @ViewBuilder art: () -> Art) -> some View {
        VStack(spacing: 20) {
            art()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 24)
            Text(title)
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 8)
    }

    private func picture(_ image: UIImage?) -> some View {
        GeometryReader { proxy in
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.15).overlay(ProgressView())
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    private var photoArt: some View { picture(art.photoSplit) }

    /// Кадр видео-примера split пополам и ручка ползунка по центру.
    private var videoArt: some View {
        picture(art.videoSplit)
            .overlay {
                Circle()
                    .fill(.white)
                    .frame(width: 34, height: 34)
                    .overlay(Image(systemName: "arrow.left.and.right").font(.system(size: 14, weight: .bold)).foregroundStyle(.black))
                    .shadow(radius: 3)
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                    Capsule().fill(.white.opacity(0.5)).frame(height: 4)
                        .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 70, height: 4) }
                }
                .foregroundStyle(.white)
                .padding(10)
                .background(.black.opacity(0.35))
            }
    }

    /// Три стартовых пресета на одном кадре.
    private var presetsArt: some View {
        VStack(spacing: 10) {
            ForEach(Array(StarterPresets.all.enumerated()), id: \.offset) { index, preset in
                ZStack(alignment: .bottomLeading) {
                    picture(index < art.presetThumbnails.count ? art.presetThumbnails[index] : nil)
                    Text(verbatim: preset.name)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
