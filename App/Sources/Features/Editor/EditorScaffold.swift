import AquaEngine
import AquaVideo
import SwiftUI

/// Что открыто в редакторе: от этого зависят тексты подтверждений и подпись кадра.
enum EditorMedia {
    case photo
    case video
}

/// Контроллер редактора: источник (фото или видео), анализ и рендер. Общий каркас (`EditorScaffold`)
/// работает с `EditorModel` и вызывает контроллер при смене правок, сравнения и жизненного цикла экрана.
@MainActor
protocol EditorController: AnyObject {
    var model: EditorModel { get }
    /// Загрузка файла (видео из iCloud), 0…1; `nil` — без процентов.
    var loadingProgress: Double? { get }
    /// Анализ (видео), 0…1; `nil` — без процентов (Magic Wand фото быстрый).
    var analysisProgress: Double? { get }
    /// Правки изменились (`model.edit`): перерисовать кадр.
    func editChanged()
    /// Режим сравнения или удержание изменились.
    func compareChanged()
    func continueSession()
    func startOver()
    /// Экран закрывается: остановить загрузку, анализ и плеер.
    func stop()
    /// Приложение уходит в фон (после автосохранения).
    func sceneDidDeactivate()
    /// Миниатюра текущего кадра «до / после» (Add Preset, S14), со знаком Free на результате.
    func splitThumbnail(maxSide: CGFloat) async -> UIImage?
    /// Можно экспортировать: анализ и превью готовы.
    var isExportReady: Bool { get }
    /// Что экспортировать (S13).
    func exportPayload() -> ExportPayload?
}

/// Общий каркас S08 / S09 + S10 (ТЗ, разд. 7): шапка, кадр, панель источника (у видео — плеер), лента
/// инструментов, ползунок с Presets, значением и иконкой split; режим «Оригинал» с Revert (D11);
/// подтверждения D10–D12 и «Continue editing / Start over»; автосохранение. Редактор всегда тёмный.
/// Отличаются только холст (`canvas`) и панель над лентой (`panel`).
struct EditorScaffold<Controller: EditorController, Canvas: View, Panel: View>: View {
    let controller: Controller
    let media: EditorMedia
    @ViewBuilder let canvas: () -> Canvas
    @ViewBuilder let panel: () -> Panel

    @State private var showsHelp = false
    @State private var showsSettings = false
    @State private var showsPresets = false
    @State private var export: ExportCoordinator
    @State private var exposureInput: String?
    @Environment(PresetLibrary.self) private var presets
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private var model: EditorModel { controller.model }

    init(controller: Controller, media: EditorMedia, @ViewBuilder canvas: @escaping () -> Canvas,
         @ViewBuilder panel: @escaping () -> Panel) {
        self.controller = controller
        self.media = media
        self.canvas = canvas
        self.panel = panel
        let model = controller.model
        _export = State(initialValue: ExportCoordinator(
            media: media, assetID: model.assetID,
            payload: { [weak controller] in controller?.exportPayload() },
            thumbnail: { [weak controller] in await controller?.splitThumbnail(maxSide: 900) },
            onSaved: { [weak model] in model?.exportSaved() },
            onOriginalReplaced: { [weak model] in model?.originalReplaced() },
            onEditAnother: { [weak model] in model?.leaveTapped() }))
    }

    var body: some View {
        VStack(spacing: 0) {
            AppHeader(trailing: [
                .init(systemImage: "square.and.arrow.down", label: "header.export", identifier: "header.export",
                      isEnabled: model.phase == .ready && controller.isExportReady && !export.isBusy) { export.begin() },
                .init(systemImage: "square.grid.3x3", label: "editor.backToGallery", identifier: "editor.back") {
                    model.leaveTapped()
                },
            ], onHelp: { showsHelp = true }, onSettings: { showsSettings = true })
            ZStack {
                canvas()
                overlay
                if ExampleMedia.isExample(model.assetID) { exampleBanner }
            }
            panel()
            if model.phase == .ready {
                if model.compare == .original {
                    originalBar
                } else {
                    controls
                }
            }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsHelp) { HelpView() }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .modifier(ExportFlowModifier(coordinator: export))
        .sheet(isPresented: $showsPresets) {
            PresetSheet(library: presets, currentID: model.presetID, currentParams: model.params,
                        thumbnail: { await controller.splitThumbnail(maxSide: 900) },
                        onApply: { model.applyPreset($0) })
        }
        .alert(promptTitle, isPresented: promptBinding, presenting: model.prompt) { prompt in
            promptButtons(prompt)
        } message: { prompt in
            promptMessage(prompt)
        }
        .alert("editor.exposure.input", isPresented: Binding(get: { exposureInput != nil }, set: { if !$0 { exposureInput = nil } })) {
            TextField("editor.exposure.placeholder", text: Binding(get: { exposureInput ?? "" }, set: { exposureInput = $0 }))
                .keyboardType(.numbersAndPunctuation)
            Button("editor.ok") {
                if let text = exposureInput { model.setExposure(text: text) }
                exposureInput = nil
            }
            Button("editor.cancel", role: .cancel) { exposureInput = nil }
        } message: {
            Text("editor.exposure.message")
        }
        .onChange(of: model.edit) { _, _ in controller.editChanged() }
        .onChange(of: model.compare) { _, _ in controller.compareChanged() }
        .onChange(of: model.isHolding) { _, _ in controller.compareChanged() }
        .onChange(of: model.isClosed) { _, closed in if closed { dismiss() } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                model.autosave()
                controller.sceneDidDeactivate()
            }
        }
        .onDisappear {
            // Уход без кнопки сетки (например, системный жест) не теряет правки.
            if !model.isClosed { model.autosave() }
            controller.stop()
        }
    }

    // MARK: Поверх кадра

    /// Пример (S15, «Try an example»): плашка над кадром.
    private var exampleBanner: some View {
        VStack {
            Text("example.banner")
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.black.opacity(0.6), in: Capsule())
                .foregroundStyle(.white)
                .padding(.top, model.showsOriginal ? 40 : 10)
                .accessibilityIdentifier("example.banner")
            Spacer()
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .loading:
            if let progress = controller.loadingProgress {
                progressBadge(title: "editor.downloading", systemImage: "icloud.and.arrow.down", progress: progress,
                              identifier: "editor.downloading")
            } else {
                ProgressView().tint(.white).controlSize(.large)
            }
        case .analyzing:
            if let progress = controller.analysisProgress {
                progressBadge(title: "editor.analyzingVideo", systemImage: "wand.and.stars", progress: progress,
                              identifier: "editor.analyzing")
            } else {
                Label("editor.analyzing", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.black.opacity(0.65), in: Capsule())
                    .foregroundStyle(.white)
                    .overlay(alignment: .bottom) { ProgressView().tint(.white).offset(y: 34) }
                    .accessibilityIdentifier("editor.analyzing")
            }
        case .failed(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text("editor.failed").font(.headline)
                Text(verbatim: message).font(.caption).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .padding()
        case .ready, .awaitingResume:
            if model.showsOriginal {
                VStack {
                    Text("editor.original")
                        .font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.top, 10)
                        .accessibilityIdentifier("editor.originalBadge")
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
    }

    /// Проценты загрузки или анализа с кнопкой Cancel (возврат в галерею без вопроса Save / Discard).
    private func progressBadge(title: LocalizedStringKey, systemImage: String, progress: Double, identifier: String) -> some View {
        VStack(spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
            ProgressView(value: min(max(progress, 0), 1))
                .tint(.white)
                .frame(width: 160)
            Text(verbatim: "\(Int((min(max(progress, 0), 1) * 100).rounded(.down))) %")
                .font(.caption.monospacedDigit())
            Button("editor.cancel") { model.leaveTapped() }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("editor.cancelAnalysis")
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 4)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Лента и ползунок

    private var controls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(model.selected.title).font(.subheadline.weight(.semibold))
                if model.selected == .magicWand {
                    Text(model.isMagicWandOn ? "editor.on" : "editor.off")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("editor.activeTool")
            ToolRibbon(model: model)
            sliderPanel
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(Color.black)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var sliderPanel: some View {
        let tool = model.sliderTool
        return HStack(spacing: 8) {
            Button {
                showsPresets = true
            } label: {
                Text("editor.presets").font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .foregroundStyle(.white)
            .accessibilityIdentifier("editor.presets")

            Slider(value: Binding(get: { model.value(tool) }, set: { model.setValue($0, for: tool) }), in: tool.range)
                .tint(model.selected.color)
                .accessibilityLabel(Text(tool.title))
                .accessibilityValue(Text(verbatim: ToolValueFormat.accessibility(model.value(tool), for: tool)))
                .accessibilityIdentifier("editor.slider")

            Text(verbatim: ToolValueFormat.display(model.value(tool), for: tool))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 52, minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.resetValue(tool) }
                .onLongPressGesture {
                    if tool == .exposure { exposureInput = String(format: "%.1f", model.value(.exposure)) }
                }
                .accessibilityLabel(Text("editor.value"))
                .accessibilityValue(Text(verbatim: ToolValueFormat.accessibility(model.value(tool), for: tool)))
                .accessibilityHint(Text(tool == .exposure ? "editor.value.hintExposure" : "editor.value.hint"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: Text("editor.value.reset")) { model.resetValue(tool) }
                .accessibilityIdentifier("editor.value")

            compareButton
        }
        .padding(.horizontal, 10)
    }

    private var compareButton: some View {
        Button {
            model.cycleCompare()
        } label: {
            Image(systemName: compareIcon)
                .font(.system(size: 20))
                .frame(width: 44, height: 44)
        }
        .foregroundStyle(.white)
        .accessibilityLabel(Text("editor.compare"))
        .accessibilityValue(Text(compareTitle))
        .accessibilityIdentifier("editor.compare")
    }

    private var compareIcon: String {
        switch model.compare {
        case .result: "rectangle.split.2x1"
        case .split: "rectangle.lefthalf.inset.filled"
        case .original: media == .video ? "film" : "photo"
        }
    }

    private var compareTitle: LocalizedStringKey {
        switch model.compare {
        case .result: "editor.compare.result"
        case .split: "editor.compare.split"
        case .original: "editor.compare.original"
        }
    }

    /// D11: в режиме «Оригинал» лента и ползунок скрыты — Revert слева, карандаш по центру.
    private var originalBar: some View {
        ZStack {
            Button {
                model.returnToEditing()
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 56, height: 56)
                    .background(Color.white.opacity(0.15), in: Circle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel(Text("editor.backToEditing"))
            .accessibilityIdentifier("editor.pencil")
            HStack {
                Button("editor.revert") { model.revertTapped() }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.leading, 16)
                    .accessibilityIdentifier("editor.revert")
                Spacer()
            }
        }
        .frame(height: 120)
        .background(Color.black)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    // MARK: Подтверждения

    private var promptBinding: Binding<Bool> {
        Binding(get: { model.prompt != nil }, set: { if !$0, model.prompt != .resume { model.prompt = nil } })
    }

    private var promptTitle: LocalizedStringKey {
        switch model.prompt {
        case .resetToAuto: "editor.prompt.resetToAuto"
        case .revert: "editor.prompt.revert"
        case .leave: "editor.prompt.leave"
        case .resume: "editor.prompt.resume"
        case nil: ""
        }
    }

    @ViewBuilder
    private func promptButtons(_ prompt: EditorModel.Prompt) -> some View {
        switch prompt {
        case .resetToAuto:
            Button("editor.prompt.reset") { model.confirmResetToAuto() }
            Button("editor.cancel", role: .cancel) { model.prompt = nil }
        case .revert:
            Button("editor.revert", role: .destructive) { model.revert() }
            Button("editor.cancel", role: .cancel) { model.prompt = nil }
        case .leave:
            Button("editor.prompt.save") { model.saveAndLeave() }
            Button("editor.prompt.discard", role: .destructive) { model.discardAndLeave() }
            Button("editor.cancel", role: .cancel) { model.prompt = nil }
        case .resume:
            Button("editor.prompt.continue") {
                model.prompt = nil
                controller.continueSession()
            }
            Button("editor.prompt.startOver") {
                model.prompt = nil
                controller.startOver()
            }
        }
    }

    @ViewBuilder
    private func promptMessage(_ prompt: EditorModel.Prompt) -> some View {
        switch (prompt, media) {
        case (.resetToAuto, _): Text("editor.prompt.resetToAuto.message")
        case (.revert, .photo): Text("editor.prompt.revert.message")
        case (.revert, .video): Text("editor.prompt.revert.messageVideo")
        case (.leave, _): Text("editor.prompt.leave.message")
        case (.resume, .photo): Text("editor.prompt.resume.message")
        case (.resume, .video): Text("editor.prompt.resume.messageVideo")
        }
    }
}

/// Лента: Magic Wand и 11 инструментов (D1). Зона касания 44 pt, выделение активного, подписи для VoiceOver.
private struct ToolRibbon: View {
    let model: EditorModel

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ToolSlot.ribbon, id: \.self) { slot in
                        button(slot).id(slot)
                    }
                }
                .padding(.horizontal, 12)
            }
            .onChange(of: model.selected) { _, slot in
                withAnimation { reader.scrollTo(slot, anchor: .center) }
            }
        }
        .frame(height: 56)
    }

    private func button(_ slot: ToolSlot) -> some View {
        let isSelected = model.selected == slot
        let isOff = slot == .magicWand && !model.isMagicWandOn
        let changed: Bool = {
            if case .tool(let tool) = slot { return model.value(tool) != tool.defaultValue }
            return false
        }()
        return Button {
            if slot == .magicWand { model.tapMagicWand() } else { model.selected = slot }
        } label: {
            ZStack {
                Circle()
                    .fill(isOff ? Color.white.opacity(0.12) : slot.color)
                    .frame(width: 44, height: 44)
                Image(systemName: slot.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isOff ? Color.white.opacity(0.6) : Color.white)
                if changed {
                    Circle().fill(.white).frame(width: 6, height: 6).offset(y: 17)
                }
            }
            .padding(3)
            .overlay(Circle().strokeBorder(isSelected ? Color.white : .clear, lineWidth: 2))
            .frame(width: 52, height: 52)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(slot.title))
        .accessibilityValue(slot == .magicWand ? Text(model.isMagicWandOn ? "editor.on" : "editor.off") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(slot.identifier)
    }
}
