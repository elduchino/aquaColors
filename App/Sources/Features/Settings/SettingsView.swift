import SwiftUI

/// S16 Настройки: крестик слева, заголовок Settings, секции со списком вариантов (выбранный — синяя галочка справа).
/// Appearance, Photo Loading Options, Photo Save Options (+ Photo Type, Photo Quality), Video Save Options,
/// Watermark (только Pro), Purchases (Restore, «Pro active»; аккаунта нет — D8), About.
struct SettingsView: View {
    @State private var settings = AppSettings.shared
    @Environment(ProAccess.self) private var pro
    @Environment(PurchaseStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showsHelp = false
    @State private var paywall: PaywallRequest?
    @State private var restoreMessage: LocalizedStringKey?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    choice("settings.appearance.system", selected: settings.appearance == .system, id: "settings.appearance.system") {
                        settings.appearance = .system
                    }
                    choice("settings.appearance.light", selected: settings.appearance == .light, id: "settings.appearance.light") {
                        settings.appearance = .light
                    }
                    choice("settings.appearance.dark", selected: settings.appearance == .dark, id: "settings.appearance.dark") {
                        settings.appearance = .dark
                    }
                } header: {
                    GroupHeader("settings.appearance")
                }
                .shellRow()
                Section {
                    choice("settings.loading.raw", selected: settings.rawPreference == .raw, id: "settings.loading.raw") {
                        settings.rawPreference = .raw
                    }
                    choice("settings.loading.jpeg", selected: settings.rawPreference == .jpeg, id: "settings.loading.jpeg") {
                        settings.rawPreference = .jpeg
                    }
                } header: {
                    GroupHeader("settings.loading")
                } footer: {
                    Text("settings.loading.footer")
                }
                .shellRow()
                Section {
                    choice("settings.save.editExisting", selected: settings.photoSaveMode == .editExisting, id: "settings.save.editExisting") {
                        settings.photoSaveMode = .editExisting
                    }
                    choice("settings.save.saveNew", selected: settings.photoSaveMode == .saveNew, id: "settings.save.saveNew") {
                        settings.photoSaveMode = .saveNew
                    }
                } header: {
                    GroupHeader("settings.save")
                } footer: {
                    Text("settings.save.footer")
                }
                .shellRow()
                Section {
                    ForEach(PhotoExportFormat.available) { format in
                        choice(LocalizedStringKey(format.title), verbatim: format.title, selected: settings.photoFormat == format,
                               id: "settings.photoType.\(format.rawValue)") {
                            settings.photoFormat = format
                        }
                    }
                } header: {
                    GroupHeader("settings.photoType")
                }
                .shellRow()
                Section {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("settings.photoQuality")
                            Spacer()
                            Text(verbatim: String(format: "%.2f", settings.photoQuality)).font(Typography.data(17)).foregroundStyle(Palette.ink2)
                        }
                        Slider(value: $settings.photoQuality, in: PhotoExportSettings.qualityRange, step: 0.01)
                            .tint(Palette.accent)
                            .accessibilityLabel(Text("settings.photoQuality"))
                            .accessibilityValue(Text(verbatim: String(format: "%.2f", settings.photoQuality)))
                            .accessibilityIdentifier("settings.photoQuality")
                    }
                } footer: {
                    Text("settings.photoQuality.footer")
                }
                .shellRow()
                Section {
                    Picker("settings.videoResolution", selection: $settings.videoResolution) {
                        ForEach(VideoResolution.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("settings.videoResolution")
                    Picker("settings.videoQuality", selection: $settings.videoQuality) {
                        ForEach(VideoQuality.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("settings.videoQuality")
                } header: {
                    GroupHeader("settings.video")
                }
                .shellRow()
                Section {
                    if pro.isPro {
                        choice("settings.watermark.off", selected: settings.proWatermark == .off, id: "settings.watermark.off") {
                            settings.proWatermark = .off
                        }
                        choice("settings.watermark.appName", selected: settings.proWatermark == .appName, id: "settings.watermark.appName") {
                            settings.proWatermark = .appName
                        }
                    } else {
                        Button {
                            paywall = pro.gate(.removeWatermark) {}
                        } label: {
                            Label("settings.watermark.pro", systemImage: "lock.fill")
                        }
                        .accessibilityIdentifier("settings.watermark.getPro")
                    }
                } header: {
                    GroupHeader("settings.watermark")
                }
                .shellRow()
                Section {
                    if pro.isPro {
                        Label {
                            Text("menu.proActive").fontWeight(.semibold)
                        } icon: {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(Palette.accent)
                        }
                            .accessibilityIdentifier("settings.proActive")
                    } else {
                        Button {
                            paywall = pro.gate(.getPro) {}
                        } label: {
                            Label {
                                Text("menu.getPro").fontWeight(.semibold)
                            } icon: {
                                Image(systemName: "crown.fill").foregroundStyle(Palette.accent)
                            }
                        }
                        .accessibilityIdentifier("settings.getPro")
                    }
                    Button {
                        Task { await restore() }
                    } label: {
                        HStack {
                            Text("paywall.restore")
                            Spacer()
                            if store.isRestoring { ProgressView() }
                        }
                    }
                    .disabled(store.isRestoring)
                    .accessibilityIdentifier("settings.restore")
                } header: {
                    GroupHeader("settings.purchases")
                }
                .shellRow()
                Section {
                    LabeledContent("settings.version") {
                        Text(verbatim: AppInfo.versionText).font(Typography.data(17)).foregroundStyle(Palette.ink2)
                    }
                    .accessibilityIdentifier("settings.version")
                    Button("menu.privacy") { openURL(AppInfo.privacyURL) }
                        .accessibilityIdentifier("settings.privacy")
                    Button("menu.terms") { openURL(AppInfo.termsURL) }
                        .accessibilityIdentifier("settings.terms")
                    Button("menu.support") { showsHelp = true }
                        .accessibilityIdentifier("settings.support")
                } header: {
                    GroupHeader("settings.about")
                }
                .shellRow()
            }
            .shellList()
            .navigationTitle("settings.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("common.close"))
                    .accessibilityIdentifier("settings.close")
                }
            }
            .navigationDestination(isPresented: $showsHelp) { HelpContent(isPushed: true) }
        }
        .preferredColorScheme(settings.appearance.colorScheme)
        .paywallSheet($paywall)
        .alert(restoreMessage ?? "", isPresented: Binding(get: { restoreMessage != nil }, set: { if !$0 { restoreMessage = nil } })) {
            Button("editor.ok") { restoreMessage = nil }
        }
        .accessibilityIdentifier("settings")
    }

    private func choice(_ title: LocalizedStringKey, verbatim: String? = nil, selected: Bool, id: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Group {
                    if let verbatim { Text(verbatim: verbatim) } else { Text(title) }
                }
                .foregroundStyle(Palette.ink)
                Spacer()
                if selected {
                    CheckMark()
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func restore() async {
        switch await store.restore() {
        case .restored: restoreMessage = "settings.restore.done"
        case .nothingToRestore: restoreMessage = "paywall.restore.nothing"
        case .cancelled: break
        case .failed: restoreMessage = "settings.restore.failed"
        }
    }
}
