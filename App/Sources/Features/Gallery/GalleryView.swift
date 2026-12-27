import Photos
import SwiftUI

/// S06: шапка, плашка Limited, сетка медиа, нижняя кнопка; пустые состояния доступа и библиотеки.
struct GalleryView: View {
    let access: PhotoAccess
    @Bindable var model: GalleryModel
    let open: (MediaRoute) -> Void
    @State private var showsMenu = false
    @State private var showsHelp = false
    @State private var showsSettings = false
    @State private var batchItems: [BatchJob.Item]?
    @State private var paywall: PaywallRequest?
    @Environment(BatchCenter.self) private var batch
    @Environment(ProAccess.self) private var pro
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 0) {
            AppHeader(trailing: [
                .init(systemImage: "square.and.arrow.down", label: "header.export", identifier: "header.export",
                      isEnabled: false) {},
                .init(systemImage: gridIcon, label: "gallery.changeGrid", identifier: "gallery.grid") {
                    model.density = model.density.next
                },
            ], onHelp: { withAnimation(.snappy) { showsMenu = true } }, onSettings: { showsSettings = true })
            if access.state == .limited, model.count > 0 {
                LimitedBanner(count: model.count) { access.presentLimitedPicker() }
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if access.state.canRead, model.count > 0 {
                bottomBar
            }
        }
        .background(Color(.systemBackground))
        .overlay {
            SideMenu(isPresented: $showsMenu, paywall: $paywall) { item in
                switch item {
                case .example(let example): open(example.route)
                case .support: showsHelp = true
                }
            }
        }
        .sheet(isPresented: $showsHelp) { HelpView() }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .paywallSheet($paywall)
        .sheet(isPresented: Binding(get: { batchItems != nil }, set: { if !$0 { batchItems = nil } })) {
            BatchChoiceSheet(count: batchItems?.count ?? 0) { choice in
                guard let items = batchItems else { return }
                batchItems = nil
                let id = batch.start(items: items, choice: choice)
                withAnimation(.snappy) { model.selection.cancel() }
                open(.batch(id))
            } onCancel: {
                batchItems = nil
            }
        }
        .alert("batch.recover.title", isPresented: Binding(get: { batch.interrupted != nil }, set: { _ in })) {
            Button("batch.recover.resume") {
                if let id = batch.resumeInterrupted() { open(.batch(id)) }
            }
            .accessibilityIdentifier("batch.recover.resume")
            Button("batch.recover.discard", role: .destructive) { batch.discardInterrupted() }
                .accessibilityIdentifier("batch.recover.discard")
        } message: {
            if let job = batch.interrupted {
                Text("batch.recover.message \(job.items.filter { $0.status == .done }.count) \(job.items.count)")
            }
        }
        .onAppear { if access.state.canRead, !model.isLoaded { model.load() } }
        .onChange(of: access.state) { _, state in if state.canRead { model.load() } }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var gridIcon: String {
        switch model.density {
        case .two: "square.grid.2x2"
        case .three: "square.grid.3x3"
        case .four: "square.grid.4x3.fill"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch access.state {
        case .notDetermined:
            EmptyStateView(systemImage: "photo.on.rectangle.angled", title: "gallery.noAccess.title",
                           message: "gallery.notDetermined.message") {
                VStack(spacing: 12) {
                    Button("access.allow") { Task { await access.request() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("gallery.allowAccess")
                    tryExampleButton
                }
            }
        case .denied:
            EmptyStateView(systemImage: "lock.shield", title: "gallery.noAccess.title",
                           message: "gallery.denied.message") {
                VStack(spacing: 12) {
                    Button("gallery.openSettings") { access.openSettings() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("gallery.openSettings")
                    tryExampleButton
                }
            }
        case .full, .limited:
            if !model.isLoaded {
                ProgressView()
            } else if model.count == 0 {
                if access.state == .limited {
                    EmptyStateView(systemImage: "checkmark.circle", title: "gallery.limitedEmpty.title",
                                   message: "gallery.limitedEmpty.message") {
                        Button("gallery.selectMore") { access.presentLimitedPicker() }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    EmptyStateView(systemImage: "photo.stack", title: "gallery.empty.title",
                                   message: "gallery.empty.message") { tryExampleButton }
                }
            } else {
                grid
            }
        }
    }

    /// Примеры работают без доступа к «Фото» (ТЗ, S03).
    private var tryExampleButton: some View {
        Button("gallery.tryExample") { open(ExampleMedia.photo.route) }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("gallery.tryExample")
    }

    private var grid: some View {
        GeometryReader { proxy in
            let columns = model.density.columns
            let side = proxy.size.width / CGFloat(columns)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 0), count: columns), spacing: 0) {
                    ForEach(0..<model.count, id: \.self) { index in
                        GalleryCell(model: model, index: index, side: side, revision: model.revision) { route in open(route) }
                    }
                }
            }
            .onAppear { model.setCellSide(side, scale: displayScale) }
            .onChange(of: side) { _, side in model.setCellSide(side, scale: displayScale) }
            .accessibilityIdentifier("gallery.grid.scroll")
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if model.selection.limitHintVisible {
                Text("gallery.maximum")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("gallery.maximumHint")
            }
            ZStack {
                mainButton
                if model.selection.isActive {
                    HStack {
                        Button("gallery.cancel") {
                            withAnimation(.snappy) { model.selection.cancel() }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("gallery.cancelSelection")
                        Spacer()
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ViewBuilder
    private var mainButton: some View {
        switch model.selection.bottomState {
        case .editSelectedDisabled, .editSelected:
            Button {
                if let route = model.routeForSingleSelection() {
                    model.selection.cancel()
                    open(route)
                }
            } label: {
                Text("gallery.editSelected").frame(minWidth: 180, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selection.bottomState == .editSelectedDisabled)
            .accessibilityIdentifier("gallery.editSelected")
        case .correct, .maximumReached:
            // Пачка S12 (D14): лимиты Free — через ProAccess (D2), затем выбор Auto / пресет.
            Button {
                let items = model.selectedBatchItems()
                let videos = items.filter(\.isVideo).count
                // Поток C: после покупки выбор Auto / пресет открывается сам.
                paywall = pro.gate(.batch(photos: items.count - videos, videos: videos)) {
                    if items.count >= 2 { batchItems = items }
                }
            } label: {
                Text("gallery.correct \(model.selection.count)").frame(minWidth: 180, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("gallery.correct")
        }
    }
}

/// Плашка Limited: «You selected N photos» + Select more photos (системный выбор).
private struct LimitedBanner: View {
    let count: Int
    let selectMore: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("gallery.limited.count \(count)")
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("gallery.selectMore", action: selectMore)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityIdentifier("gallery.selectMore")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.12))
        .accessibilityElement(children: .contain)
    }
}

/// Пустое состояние: иконка, заголовок, текст и действие. Не выглядит как ошибка.
struct EmptyStateView<Action: View>: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    @ViewBuilder let action: () -> Action

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title).font(.title3.bold()).multilineTextAlignment(.center)
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                action().padding(.top, 6)
            }
            .padding(32)
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        }
    }
}
