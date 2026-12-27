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
        .background(Palette.background)
        .tint(Palette.ink)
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

    /// Крестик поверх картинки (всегда виден, 44 pt).
    private var closeButton: some View {
        Button(action: onClose) {
            OverlayIconLabel(systemImage: "xmark")
        }
        .padding(.leading, Spacing.xs)
        .padding(.top, Spacing.xxs)
        .accessibilityLabel(Text("common.close"))
        .accessibilityIdentifier("paywall.close")
    }

    // MARK: Предложение

    private var offerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Тот же split, что в редакторе: линия один раз «проявляет» коррекцию.
                SplitPicture(original: art.photoOriginal, result: art.photoResult)
                    .frame(height: 300)
                    .accessibilityElement()
                    .accessibilityLabel(Text("paywall.image"))
                VStack(alignment: .leading, spacing: Spacing.m) {
                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text("paywall.title")
                            .font(Typography.display())
                            .foregroundStyle(Palette.ink)
                            .accessibilityAddTraits(.isHeader)
                        if let title = reason.title {
                            Text(title)
                                .font(Typography.callout)
                                .foregroundStyle(Palette.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("paywall.reason")
                        }
                    }
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        benefit("paywall.benefit.watermark", systemImage: "nosign")
                        benefit("paywall.benefit.video", systemImage: "film")
                        benefit("paywall.benefit.presets", systemImage: "square.3.layers.3d")
                        benefit("paywall.benefit.batch", systemImage: "square.grid.3x3.fill")
                    }
                    planCard
                    statusMessage
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Spacing.m) {
                            restoreButton
                            Spacer(minLength: 0)
                            legalButtons
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            restoreButton
                            HStack(spacing: Spacing.m) { legalButtons }
                        }
                    }
                }
                .padding(.horizontal, Spacing.l)
                .padding(.top, Spacing.l)
                .padding(.bottom, Spacing.l)
            }
        }
        .ignoresSafeArea(edges: .top)
        // Continue закреплена внизу: при крупном шрифте её не надо долистывать.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            continueButton
                .padding(.horizontal, Spacing.l)
                .padding(.top, Spacing.s)
                .padding(.bottom, Spacing.s)
                .background(Palette.background)
        }
    }

    private var continueButton: some View {
        Button {
            Task { await buy() }
        } label: {
            ZStack {
                Text(status.isFailure ? "common.retry" : "paywall.continue").opacity(store.isPurchasing ? 0 : 1)
                if store.isPurchasing { ProgressView().tint(Palette.onAccent) }
            }
        }
        .buttonStyle(.primary)
        // Без цены покупать нечего: Retry — в карточке тарифа.
        .disabled(store.isPurchasing || store.isRestoring || !hasPrice)
        .accessibilityIdentifier("paywall.continue")
    }

    private var restoreButton: some View {
        Button {
            Task { await restore() }
        } label: {
            ZStack(alignment: .leading) {
                Text("paywall.restore").opacity(store.isRestoring ? 0 : 1)
                if store.isRestoring { ProgressView() }
            }
        }
        .buttonStyle(.text)
        .font(.subheadline)
        .disabled(store.isPurchasing || store.isRestoring)
        .accessibilityIdentifier("paywall.restore")
    }

    @ViewBuilder
    private var legalButtons: some View {
        Button("paywall.terms") { openURL(AppInfo.termsURL) }
            .buttonStyle(.text(Palette.ink2))
            .font(.subheadline.weight(.regular))
            .accessibilityIdentifier("paywall.terms")
        Button("paywall.privacy") { openURL(AppInfo.privacyURL) }
            .buttonStyle(.text(Palette.ink2))
            .font(.subheadline.weight(.regular))
            .accessibilityIdentifier("paywall.privacy")
    }

    /// Преимущество: глиф того, что открывается (не галочка), и подпись.
    @ScaledMetric(relativeTo: .body) private var benefitIconWidth: CGFloat = 28

    private func benefit(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label {
            Text(title).font(Typography.body).foregroundStyle(Palette.ink)
        } icon: {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(Palette.ink)
                .frame(width: benefitIconWidth)
        }
    }

    private var hasPrice: Bool {
        if case .loaded = store.productState { true } else { false }
    }

    /// Один тариф (выбран): контур 3 pt Clownfish без тени; Lifetime, «One-time purchase», цена из StoreKit.
    private var planCard: some View {
        HStack(alignment: .center, spacing: Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text("paywall.plan.lifetime").font(Typography.title).foregroundStyle(Palette.ink)
                Text("paywall.plan.oneTime").font(.subheadline).foregroundStyle(Palette.ink2)
            }
            Spacer(minLength: Spacing.s)
            switch store.productState {
            case .loading:
                ProgressView()
            case .loaded(let price):
                Text(verbatim: price)
                    .font(Typography.price)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .accessibilityIdentifier("paywall.price")
            case .unavailable:
                Button("common.retry") { Task { await store.loadProduct() } }
                    .buttonStyle(.text)
                    .font(.subheadline)
                    .accessibilityIdentifier("paywall.price.retry")
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .frame(minHeight: 72)
        .overlay(RoundedRectangle(cornerRadius: Radius.group).strokeBorder(Palette.accent, lineWidth: Line.selection))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("paywall.plan")
    }

    @ViewBuilder
    private var statusMessage: some View {
        switch status {
        case .pending:
            message("paywall.pending", systemImage: "hourglass", color: Palette.warning)
        case .failed(let text):
            message(LocalizedStringKey(stringLiteral: text), systemImage: "exclamationmark.triangle.fill", color: Palette.warning, verbatim: text)
        case .nothingToRestore:
            message("paywall.restore.nothing", systemImage: "info.circle", color: Palette.ink2)
        case .idle, .success:
            if store.productState == .unavailable {
                message("paywall.unavailable", systemImage: "wifi.exclamationmark", color: Palette.warning)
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
        .foregroundStyle(Palette.ink)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("paywall.message")
    }

    // MARK: Успех

    private var successView: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Spacer()
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 56))
                .foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            Text("paywall.success.title")
                .font(Typography.display())
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("paywall.success")
            Text("paywall.success.message")
                .font(Typography.callout)
                .foregroundStyle(Palette.ink2)
            Spacer()
            Button(action: onClose) {
                Text("paywall.continue")
            }
            .buttonStyle(.primary)
            .accessibilityIdentifier("paywall.success.continue")
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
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
