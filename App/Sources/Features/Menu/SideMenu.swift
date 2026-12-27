import SwiftUI

/// S15 Боковое меню: выезжает слева поверх затемнённой галереи, крестик сверху. Пункты: Example Photo, Example Video,
/// Support (→ S18), Privacy Policy, Terms & Conditions, Get Pro (выделен; у Pro — «Pro active»).
struct SideMenu: View {
    enum Destination {
        case example(ExampleMedia)
        case support
    }

    @Binding var isPresented: Bool
    @Binding var paywall: PaywallRequest?
    let navigate: (Destination) -> Void

    @Environment(ProAccess.self) private var pro
    @Environment(\.openURL) private var openURL

    private static let width: CGFloat = 300

    var body: some View {
        ZStack(alignment: .leading) {
            if isPresented {
                Palette.deep.opacity(0.5)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                    .accessibilityLabel(Text("common.close"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("menu.dim")
                    .transition(.opacity)
                panel
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.snappy, value: isPresented)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: Size.touch, height: Size.touch)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Palette.ink)
                .accessibilityLabel(Text("common.close"))
                .accessibilityIdentifier("menu.close")
                Spacer()
            }
            .padding(.leading, 8)
            Text(verbatim: AppInfo.displayName)
                .font(Typography.display(26))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, Spacing.sheet)
                .padding(.top, Spacing.xs)
                .padding(.bottom, Spacing.m)
                .accessibilityAddTraits(.isHeader)
            row("menu.examplePhoto", systemImage: "photo", id: "menu.examplePhoto") { go(.example(.photo)) }
            row("menu.exampleVideo", systemImage: "film", id: "menu.exampleVideo") { go(.example(.video)) }
            Palette.hairline.frame(height: 1).padding(.vertical, Spacing.xs).padding(.horizontal, Spacing.sheet)
            row("menu.support", systemImage: "questionmark.circle", id: "menu.support") { go(.support) }
            row("menu.privacy", systemImage: "hand.raised", id: "menu.privacy") { openURL(AppInfo.privacyURL) }
            row("menu.terms", systemImage: "doc.text", id: "menu.terms") { openURL(AppInfo.termsURL) }
            Palette.hairline.frame(height: 1).padding(.vertical, Spacing.xs).padding(.horizontal, Spacing.sheet)
            if pro.isPro {
                Label {
                    Text("menu.proActive").foregroundStyle(Palette.ink)
                } icon: {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Palette.accent)
                }
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, Spacing.sheet)
                    .frame(minHeight: 48)
                    .accessibilityIdentifier("menu.proActive")
            } else {
                Button {
                    close()
                    paywall = pro.gate(.getPro) {}
                } label: {
                    Text("menu.getPro")
                }
                .buttonStyle(.primary)
                .padding(.horizontal, Spacing.m)
                .padding(.top, Spacing.xs)
                .accessibilityIdentifier("menu.getPro")
            }
            Spacer()
        }
        .frame(width: Self.width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.background.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("menu")
    }

    private func row(_ title: LocalizedStringKey, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title).foregroundStyle(Palette.ink)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(Palette.ink2)
            }
                .font(Typography.body)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, Spacing.sheet)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func go(_ destination: Destination) {
        close()
        navigate(destination)
    }

    private func close() {
        isPresented = false
    }
}
