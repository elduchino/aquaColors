import SwiftUI

/// S17 Paywall (и S04 — тот же экран при первом запуске). Один тариф (D7): крестик всегда виден, «Get Pro» и
/// split «до / после» из примера, выгоды (только то, что реально открывается), карточка «Lifetime · one-time
/// purchase» с ценой из StoreKit, Continue, Restore purchases, Terms и Privacy. Текста об автопродлении нет.
///
/// Покупка: успех — «You are Pro» и Continue (закрытие → `ProAccess.paywallClosed` выполняет исходное действие);
/// отмена системного диалога — назад без сообщений; Ask to Buy — понятный текст; ошибка — текст и Retry.
struct PaywallView: View {
    let reason: PaywallReason
    let onClose: () -> Void

    @Environment(PurchaseStore.self) private var store
    @Environment(ProAccess.self) private var pro
    @Environment(\.openURL) private var openURL
    @State private var art = ExampleArt.shared
    @State private var status: Status = .idle
    /// Pro уже был при открытии (например, Restore на другом экране) — не показывать «You are Pro» поверх.
    @State private var wasPro = false

    enum Status: Equatable {
        case idle
        case pending
        case failed(String)
        case nothingToRestore
        case success
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if status == .success {
                successView
            } else {
                offerView
            }
            closeButton
        }
        .background(Color(.systemBackground))
        .task {
            wasPro = pro.isPro
            art.prepare()
            await store.loadProduct()
        }
        .onChange(of: pro.isPro) { _, isPro in
            // Покупка пришла через `Transaction.updates` (Ask to Buy одобрен, Restore) — экран успеха.
            if isPro, !wasPro { status = .success }
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(.thinMaterial, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .padding(.leading, 12)
        .padding(.top, 8)
        .accessibilityLabel(Text("common.close"))
        .accessibilityIdentifier("paywall.close")
    }

    // MARK: Предложение

    private var offerView: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("paywall.title")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .padding(.top, 52)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    if let image = art.photoSplit {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [Color(red: 0.15, green: 0.4, blue: 0.4), Color(red: 0.1, green: 0.35, blue: 0.7)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
                }
                .frame(height: 190)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel(Text("paywall.image"))
                if let title = reason.title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("paywall.reason")
                }
                VStack(alignment: .leading, spacing: 10) {
                    benefit("paywall.benefit.watermark", systemImage: "drop.fill")
                    benefit("paywall.benefit.video", systemImage: "film")
                    benefit("paywall.benefit.presets", systemImage: "slider.horizontal.3")
                    benefit("paywall.benefit.batch", systemImage: "square.stack.3d.up")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                planCard
                statusMessage
                Button {
                    Task { await buy() }
                } label: {
                    ZStack {
                        Text(status.isFailure ? "common.retry" : "paywall.continue").opacity(store.isPurchasing ? 0 : 1)
                        if store.isPurchasing { ProgressView().tint(.white) }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                // Без цены покупать нечего: Retry — в карточке тарифа.
                .disabled(store.isPurchasing || store.isRestoring || !hasPrice)
                .accessibilityIdentifier("paywall.continue")
                Button {
                    Task { await restore() }
                } label: {
                    ZStack {
                        Text("paywall.restore").opacity(store.isRestoring ? 0 : 1)
                        if store.isRestoring { ProgressView() }
                    }
                    .frame(minHeight: 44)
                }
                .disabled(store.isPurchasing || store.isRestoring)
                .accessibilityIdentifier("paywall.restore")
                HStack(spacing: 20) {
                    Button("paywall.terms") { openURL(AppInfo.termsURL) }
                        .accessibilityIdentifier("paywall.terms")
                    Button("paywall.privacy") { openURL(AppInfo.privacyURL) }
                        .accessibilityIdentifier("paywall.privacy")
                }
                .font(.footnote)
                .frame(minHeight: 44)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    private func benefit(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label {
            Text(title).font(.body.weight(.medium))
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
        }
    }

    private var hasPrice: Bool {
        if case .loaded = store.productState { true } else { false }
    }

    /// Одна карточка тарифа (выбрана): Lifetime, «one-time purchase», цена из StoreKit.
    private var planCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("paywall.plan.lifetime").font(.headline)
                Text("paywall.plan.oneTime").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            switch store.productState {
            case .loading:
                ProgressView()
            case .loaded(let price):
                Text(verbatim: price)
                    .font(.title3.bold())
                    .accessibilityIdentifier("paywall.price")
            case .unavailable:
                Button("common.retry") { Task { await store.loadProduct() } }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("paywall.price.retry")
            }
        }
        .padding(16)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 2))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("paywall.plan")
    }

    @ViewBuilder
    private var statusMessage: some View {
        switch status {
        case .pending:
            message("paywall.pending", systemImage: "hourglass", color: .orange)
        case .failed(let text):
            message(LocalizedStringKey(stringLiteral: text), systemImage: "exclamationmark.triangle.fill", color: .orange, verbatim: text)
        case .nothingToRestore:
            message("paywall.restore.nothing", systemImage: "info.circle", color: .secondary)
        case .idle, .success:
            if store.productState == .unavailable {
                message("paywall.unavailable", systemImage: "wifi.exclamationmark", color: .secondary)
            }
        }
    }

    private func message(_ key: LocalizedStringKey, systemImage: String, color: Color, verbatim: String? = nil) -> some View {
        Label {
            if let verbatim { Text(verbatim: verbatim) } else { Text(key) }
        } icon: {
            Image(systemName: systemImage).foregroundStyle(color)
        }
        .font(.subheadline)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("paywall.message")
    }

    // MARK: Успех

    private var successView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 72))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("paywall.success.title")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("paywall.success")
            Text("paywall.success.message")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button(action: onClose) {
                Text("paywall.continue").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("paywall.success.continue")
        }
        .padding(24)
    }

    // MARK: Действия

    private func buy() async {
        status = .idle
        switch await store.purchase() {
        case .purchased: status = .success
        case .cancelled: status = .idle
        case .pending: status = .pending
        case .failed(let text): status = .failed(text)
        }
    }

    private func restore() async {
        status = .idle
        switch await store.restore() {
        case .restored: status = .success
        case .nothingToRestore: status = .nothingToRestore
        case .cancelled: status = .idle
        case .failed(let text): status = .failed(text)
        }
    }
}

private extension PaywallView.Status {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

/// Лист paywall для гейта `ProAccess.gate`: после закрытия (крестик, жест, Continue на «You are Pro»)
/// отложенное действие выполняется, если покупка его открыла.
struct PaywallSheetModifier: ViewModifier {
    @Binding var request: PaywallRequest?
    @Environment(ProAccess.self) private var pro
    @State private var shown: PaywallRequest?

    func body(content: Content) -> some View {
        content.sheet(item: $request, onDismiss: {
            if let shown {
                self.shown = nil
                pro.paywallClosed(shown)
            }
        }) { request in
            PaywallView(reason: request.reason) { self.request = nil }
                .onAppear { shown = request }
                .presentationDragIndicator(.visible)
        }
    }
}

extension View {
    /// Показывает S17 по запросу гейта (`ProAccess.gate`) и выполняет отложенное действие после покупки.
    func paywallSheet(_ request: Binding<PaywallRequest?>) -> some View {
        modifier(PaywallSheetModifier(request: request))
    }
}
