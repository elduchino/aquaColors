import MessageUI
import SwiftUI

/// S18 Помощь: разделы-аккордеоны из ТЗ (без вопроса про подписку — подписок нет, D7), Contact Support
/// (письмо с версией приложения, моделью и iOS; без почты — `mailto:`), Show onboarding again.
/// Открывается листом с крестиком («?» в редакторе) или переходом (S15 → Support, S16 → Support).
struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HelpContent(isPushed: false)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel(Text("common.close"))
                        .accessibilityIdentifier("help.close")
                    }
                }
        }
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }
}

struct HelpContent: View {
    /// Открыт переходом из S16 (кнопка «назад» системная).
    let isPushed: Bool

    @Environment(LaunchFlow.self) private var flow
    @Environment(\.openURL) private var openURL
    @State private var showsMail = false
    @State private var expanded: Set<Topic> = []

    enum Topic: String, CaseIterable, Identifiable {
        case howItWorks
        case flicker
        case rawOrJPEG
        case watermark
        case restore

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .howItWorks: "help.howItWorks.title"
            case .flicker: "help.flicker.title"
            case .rawOrJPEG: "help.raw.title"
            case .watermark: "help.watermark.title"
            case .restore: "help.restore.title"
            }
        }

        var body: LocalizedStringKey {
            switch self {
            case .howItWorks: "help.howItWorks.body"
            case .flicker: "help.flicker.body"
            case .rawOrJPEG: "help.raw.body"
            case .watermark: "help.watermark.body"
            case .restore: "help.restore.body"
            }
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(Topic.allCases) { topic in
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(topic) },
                                                        set: { if $0 { expanded.insert(topic) } else { expanded.remove(topic) } })) {
                        Text(topic.body)
                            .font(.subheadline)
                            .lineSpacing(2)
                            .foregroundStyle(Palette.ink2)
                            .padding(.vertical, 4)
                    } label: {
                        Text(topic.title).font(.body.weight(.medium)).foregroundStyle(Palette.ink)
                    }
                    .accessibilityIdentifier("help.\(topic.rawValue)")
                }
            }
            .shellRow()
            Section {
                Button {
                    contactSupport()
                } label: {
                    Label("help.contact", systemImage: "envelope")
                }
                .accessibilityIdentifier("help.contact")
                Button {
                    flow.replayOnboarding()
                } label: {
                    Label("help.showOnboarding", systemImage: "rectangle.stack")
                }
                .accessibilityIdentifier("help.showOnboarding")
            } footer: {
                Text("help.contact.footer \(AppInfo.supportEmail)")
            }
            .shellRow()
        }
        .shellList()
        .navigationTitle("help.title")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsMail) {
            SupportMailView().ignoresSafeArea()
        }
        .accessibilityIdentifier("help")
    }

    private func contactSupport() {
        if MFMailComposeViewController.canSendMail() {
            showsMail = true
        } else if let url = SupportMail.mailtoURL() {
            openURL(url)
        }
    }
}

/// Письмо в поддержку: тема и служебные строки (версия, модель, iOS). Медиа и имена файлов не прикладываются.
enum SupportMail {
    static var subject: String { String(localized: "help.mail.subject \(AppInfo.displayName)") }

    @MainActor static var body: String {
        "\n\n—\n\(AppInfo.displayName) \(AppInfo.versionText)\n\(AppInfo.deviceModel)\n\(AppInfo.systemText)"
    }

    @MainActor static func mailtoURL() -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = AppInfo.supportEmail
        components.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
        return components.url
    }
}

/// `MFMailComposeViewController` с предзаполненным письмом.
struct SupportMailView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: { dismiss() }) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setToRecipients([AppInfo.supportEmail])
        controller.setSubject(SupportMail.subject)
        controller.setMessageBody(SupportMail.body, isHTML: false)
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let dismiss: @MainActor () -> Void
        init(dismiss: @escaping @MainActor () -> Void) { self.dismiss = dismiss }

        nonisolated func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult,
                                               error: Error?) {
            Task { @MainActor in self.dismiss() }
        }
    }
}
