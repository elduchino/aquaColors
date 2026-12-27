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
                Color.black.opacity(0.4)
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
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .accessibilityLabel(Text("common.close"))
                .accessibilityIdentifier("menu.close")
                Spacer()
            }
            .padding(.leading, 8)
            Text(verbatim: AppInfo.displayName)
                .font(.title3.bold())
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .accessibilityAddTraits(.isHeader)
            row("menu.examplePhoto", systemImage: "photo", id: "menu.examplePhoto") { go(.example(.photo)) }
            row("menu.exampleVideo", systemImage: "film", id: "menu.exampleVideo") { go(.example(.video)) }
            Divider().padding(.vertical, 6)
            row("menu.support", systemImage: "questionmark.circle", id: "menu.support") { go(.support) }
            row("menu.privacy", systemImage: "hand.raised", id: "menu.privacy") { openURL(AppInfo.privacyURL) }
            row("menu.terms", systemImage: "doc.text", id: "menu.terms") { openURL(AppInfo.termsURL) }
            Divider().padding(.vertical, 6)
            if pro.isPro {
                Label("menu.proActive", systemImage: "checkmark.seal.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 48)
                    .accessibilityIdentifier("menu.proActive")
            } else {
                Button {
                    close()
                    paywall = pro.gate(.getPro) {}
                } label: {
                    Label("menu.getPro", systemImage: "crown.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .accessibilityIdentifier("menu.getPro")
            }
            Spacer()
        }
        .frame(width: Self.width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(.systemBackground).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("menu")
    }

    private func row(_ title: LocalizedStringKey, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, 20)
                .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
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
