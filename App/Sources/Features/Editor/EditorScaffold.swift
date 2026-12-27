import AquaEngine
import AquaVideo
import SwiftUI
import UIKit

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
    /// Миниатюры пресетов S11 на текущем кадре: те же правки поверх анализа файла, по одной на набор `Params`.
    func presetPreviews(_ params: [Params], maxSide: CGFloat) async -> [UIImage?]
    /// Анализ миниатюр: по смене значения открытый лист S11 отменяет рендер и строит их заново.
    var presetPreviewKey: PresetPreviewKey { get }
    /// Номер исходного кадра миниатюр (меняется при воспроизведении видео): лист перестраивает их следом,
    /// не прерывая идущий рендер.
    var presetPreviewFrame: Int { get }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealFinished = 0

    private var model: EditorModel { controller.model }

    init(controller: Controller, media: EditorMedia, @ViewBuilder canvas: @escaping () -> Canvas,
         @ViewBuilder panel: @escaping () -> Panel) {
        self.controller = controller
        self.media = media
        self.canvas = canvas
        self.panel = panel
        let model = controller.model
        model.revealsOnReady = DesignFlags.revealEnabled && !UIAccessibility.isReduceMotionEnabled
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
            ], onHelp: { showsHelp = true }, onSettings: { showsSettings = true }, background: Palette.Editor.background)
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
        .background(Palette.Editor.background)
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsHelp) { HelpView() }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .modifier(ExportFlowModifier(coordinator: export))
        .sheet(isPresented: $showsPresets) {
            PresetSheet(library: presets, currentID: model.presetID, currentParams: model.params,
                        sourceKey: { controller.presetPreviewKey },
                        sourceFrame: { controller.presetPreviewFrame },
                        previews: { await controller.presetPreviews($0, maxSide: 144) },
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
        .onChange(of: model.compare) { _, _ in
            model.reveal = nil
            controller.compareChanged()
        }
        .onChange(of: model.isHolding) { _, _ in
            model.reveal = nil
            controller.compareChanged()
        }
        .onChange(of: model.reveal) { _, _ in controller.compareChanged() }
        .onChange(of: reduceMotion) { _, reduce in model.revealsOnReady = DesignFlags.revealEnabled && !reduce }
        .task(id: model.revealRequest) { await runReveal() }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: revealFinished)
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

    // MARK: Фирменное движение

    /// «Проявление»: кадр показан оригиналом, линия split выходит из правого края и за 0.9 с проходит к левому,
    /// справа остаётся результат Magic Wand. Любое касание сравнения или удержание прерывает движение.
    private func runReveal() async {
        guard model.revealRequest > 0, model.reveal != nil else { return }
        // Короткая пауза: результат успевает отрисоваться справа от линии.
        try? await Task.sleep(for: .milliseconds(200))
        let start = CACurrentMediaTime()
        var last = model.reveal
        while !Task.isCancelled, model.reveal == last {
            let t = min(1, (CACurrentMediaTime() - start) / Motion.reveal)
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let x = 1 - eased
            model.reveal = x
            last = x
            if t >= 1 { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        if model.reveal != nil {
            model.reveal = nil
            revealFinished += 1
        }
    }

    // MARK: Поверх кадра

    /// Пример (S15, «Try an example»): метка в левом верхнем углу кадра.
    private var exampleBanner: some View {
        VStack(alignment: .leading) {
            FrameTag(text: Text("example.banner"), systemImage: "sparkles", iconColor: Palette.accent)
                .padding(.top, model.showsOriginal ? 44 : Spacing.s)
                .padding(.leading, Spacing.s)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("example.banner")
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .loading:
            if let progress = controller.loadingProgress {
                progressBadge(title: "editor.downloading", systemImage: "icloud.and.arrow.down", progress: progress,
                              spectrum: false, identifier: "editor.downloading")
            } else {
                ProgressView().tint(.white).controlSize(.large)
            }
        case .analyzing:
            if let progress = controller.analysisProgress {
                progressBadge(title: "editor.analyzingVideo", systemImage: "wand.and.stars", progress: progress,
                              spectrum: true, identifier: "editor.analyzing")
            } else {
                HStack(spacing: Spacing.xs) {
                    ProgressView().tint(.white)
                    Text("editor.analyzing").font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                .background(RoundedRectangle(cornerRadius: Radius.thumbnail).fill(Color.black.opacity(0.65)))
                .foregroundStyle(.white)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("editor.analyzing")
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Label("editor.failed", systemImage: "exclamationmark.triangle.fill")
                    .font(Typography.title)
                    .foregroundStyle(Palette.sunlit)
                Text(verbatim: message).font(.subheadline).foregroundStyle(Palette.Editor.ink)
                Text("editor.failed.hint").font(.footnote).foregroundStyle(Palette.Editor.ink2)
            }
            .padding(Spacing.m)
            .frame(maxWidth: 340, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.group).fill(Palette.Editor.panel))
            .padding(Spacing.l)
        case .ready, .awaitingResume:
            if model.showsOriginal {
                VStack {
                    FrameTag(text: Text("editor.original"), dot: Palette.before)
                        .padding(.top, Spacing.s)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("editor.originalBadge")
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
    }

    /// Проценты загрузки или анализа с кнопкой Cancel (возврат в галерею без вопроса Save / Discard).
    /// Анализ — полоса спектра глубины: цвет «возвращается» по мере готовности.
    private func progressBadge(title: LocalizedStringKey, systemImage: String, progress: Double, spectrum: Bool,
                               identifier: String) -> some View {
        let value = min(max(progress, 0), 1)
        return VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: systemImage).font(.subheadline.weight(.semibold))
                Spacer(minLength: Spacing.s)
                Text(verbatim: "\(Int((value * 100).rounded(.down))) %")
                    .font(Typography.data(17))
            }
            ProgressBar(value: value, height: 4, spectrum: spectrum, track: Palette.Editor.raised, fill: .white)
            Button("editor.cancel") { model.leaveTapped() }
                .buttonStyle(.text(.white))
                .font(.subheadline)
                .accessibilityIdentifier("editor.cancelAnalysis")
        }
        .padding(.horizontal, Spacing.m).padding(.top, Spacing.s).padding(.bottom, Spacing.xxs)
        .frame(width: 260)
        .background(RoundedRectangle(cornerRadius: Radius.group).fill(Color.black.opacity(0.7)))
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Лента и ползунок

    private var controls: some View {
        VStack(spacing: Spacing.xxs) {
            HStack(spacing: 6) {
                Text(model.selected.title).font(Typography.title)
                if model.selected == .magicWand {
                    Text(model.isMagicWandOn ? "editor.on" : "editor.off")
                        .font(Typography.title.weight(.regular))
                        .foregroundStyle(Palette.Editor.ink2)
                }
            }
            .foregroundStyle(Palette.Editor.ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Spacing.m)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("editor.activeTool")
            ToolRibbon(model: model)
            sliderPanel
        }
        .padding(.top, Spacing.s)
        .padding(.bottom, Spacing.xxs)
        .background(Palette.Editor.background)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var sliderPanel: some View {
        let tool = model.sliderTool
        return HStack(spacing: Spacing.xs) {
            Button {
                showsPresets = true
            } label: {
                Label("editor.presets", systemImage: "square.3.layers.3d")
                    .font(.subheadline.weight(.semibold))
                    .labelStyle(PresetsLabelStyle())
            }
            .buttonStyle(.text(.white))
            .accessibilityIdentifier("editor.presets")

            // Вид — `ValueSlider`; касания, VoiceOver и UI-тесты — настоящий `UISlider` с прозрачными дорожкой
            // и бегунком поверх (XCUITest двигает только настоящий слайдер).
            ZStack {
                ValueSlider(value: .constant(model.value(tool)), range: tool.range, signed: tool.isSigned,
                            spectrum: tool == .colorCorrection)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                ClearSlider(value: Binding(get: { model.value(tool) }, set: { model.setValue($0, for: tool) }),
                            range: tool.range, label: tool.titleText,
                            valueText: ToolValueFormat.accessibility(model.value(tool), for: tool),
                            identifier: "editor.slider")
            }
            .frame(height: Size.touch)

            Text(verbatim: ToolValueFormat.display(model.value(tool), for: tool))
                .font(Typography.value)
                .foregroundStyle(Palette.Editor.ink)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 60, minHeight: Size.touch, alignment: .trailing)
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
        .padding(.horizontal, Spacing.s)
    }

    private var compareButton: some View {
        Button {
            model.cycleCompare()
        } label: {
            Image(systemName: compareIcon)
                .font(.system(size: Size.icon))
                .frame(width: Size.touch, height: Size.touch)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Palette.Editor.ink)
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
                    .background(Palette.Editor.raised, in: Circle())
            }
            .foregroundStyle(Palette.Editor.ink)
            .accessibilityLabel(Text("editor.backToEditing"))
            .accessibilityIdentifier("editor.pencil")
            HStack {
                Button("editor.revert") { model.revertTapped() }
                    .buttonStyle(.text(.white))
                    .padding(.leading, Spacing.m)
                    .accessibilityIdentifier("editor.revert")
                Spacer()
            }
        }
        .frame(height: 120)
        .background(Palette.Editor.background)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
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

/// Значок + подпись Presets; на размерах Accessibility — только значок (подпись остаётся для VoiceOver).
private struct PresetsLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            if !typeSize.isAccessibilitySize { configuration.title }
        }
    }
}

/// Лента: Magic Wand и 11 инструментов (D1). Монохромные кружки 48 pt; активный — белый с кольцом Clownfish;
/// включённый Magic Wand — кольцо спектра глубины; изменённый вручную — точка Clownfish. Подпись активного
/// инструмента — над лентой, у каждой кнопки — подпись VoiceOver.
private struct ToolRibbon: View {
    let model: EditorModel
    @Namespace private var ring

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(ToolSlot.ribbon, id: \.self) { slot in
                        button(slot).id(slot)
                    }
                }
                .padding(.horizontal, Spacing.s)
            }
            .onChange(of: model.selected) { _, slot in
                withAnimation { reader.scrollTo(slot, anchor: .center) }
            }
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.94),
                                     .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .frame(height: 72)
    }

    private func button(_ slot: ToolSlot) -> some View {
        let isSelected = model.selected == slot
        let isWandOn = slot == .magicWand && model.isMagicWandOn
        let changed: Bool = {
            if case .tool(let tool) = slot { return model.edit?.manuallyChangedTools.contains(tool) ?? false }
            return false
        }()
        return Button {
            if slot == .magicWand { model.tapMagicWand() } else { model.selected = slot }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    if isWandOn {
                        Circle()
                            .strokeBorder(AngularGradient(colors: Palette.spectrum + [Palette.spectrum[0]], center: .center),
                                          lineWidth: Line.selection)
                    } else if isSelected {
                        Circle().strokeBorder(Palette.accent, lineWidth: Line.selection)
                            .matchedGeometryEffect(id: "ring", in: ring)
                    }
                    Circle()
                        .fill(isSelected ? Color.white : Palette.Editor.raised)
                        .frame(width: Size.tool, height: Size.tool)
                    ToolGlyph(slot: slot)
                        .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.88))
                }
                .frame(width: 60, height: 60)
                Circle().fill(changed ? Palette.after : .clear).frame(width: 5, height: 5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Motion.response, value: isSelected)
        .accessibilityLabel(Text(slot.title))
        .accessibilityValue(slot == .magicWand ? Text(model.isMagicWandOn ? "editor.on" : "editor.off") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(slot.identifier)
    }
}

/// Ползунок со значением: дорожка 6 pt (графит), заполнение белое; у знаковых — от центра; у Color Correction —
/// спектр глубины (цвет «возвращается» к красному). Бегунок — белый круг 30 pt. Касание и перетаскивание
/// по всей высоте 44 pt. Для VoiceOver и UI-тестов — представление системным `Slider`.
struct ValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var signed = false
    var spectrum = false

    private static let thumb: CGFloat = 30

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let span = max(range.upperBound - range.lowerBound, .ulpOfOne)
            let fraction = CGFloat((min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span)
            let usable = max(width - Self.thumb, 1)
            let thumbX = Self.thumb / 2 + usable * fraction
            let zeroX = Self.thumb / 2 + usable * CGFloat((0 - range.lowerBound) / span)
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.Editor.raised).frame(height: 6)
                if spectrum {
                    Capsule()
                        .fill(LinearGradient(colors: Palette.spectrum, startPoint: .leading, endPoint: .trailing))
                        .frame(height: 6)
                        .mask(alignment: .leading) { Capsule().frame(width: thumbX, height: 6) }
                } else if signed {
                    let lo = min(thumbX, zeroX), hi = max(thumbX, zeroX)
                    Capsule().fill(.white).frame(width: max(hi - lo, 0), height: 6).offset(x: lo)
                    Rectangle().fill(Color.white.opacity(0.5)).frame(width: 2, height: 12).offset(x: zeroX - 1)
                } else {
                    Capsule().fill(.white).frame(width: thumbX, height: 6)
                }
                Circle().fill(.white)
                    .frame(width: Self.thumb, height: Self.thumb)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .offset(x: thumbX - Self.thumb / 2)
            }
            .frame(height: Size.touch)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let f = Double(min(max((drag.location.x - Self.thumb / 2) / usable, 0), 1))
                value = range.lowerBound + f * span
            })
        }
        .frame(height: Size.touch)
    }
}

/// Настоящий `UISlider` без видимых дорожки и бегунка: принимает касания, VoiceOver и XCUITest
/// (`adjust(toNormalizedSliderPosition:)`), а рисует `ValueSlider` под ним. Бегунок прозрачный, 30 pt — как у вида.
struct ClearSlider: UIViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    let valueText: String
    let identifier: String

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        let clear = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { _ in }
        slider.setThumbImage(clear, for: .normal)
        slider.setThumbImage(clear, for: .highlighted)
        let track = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        slider.setMinimumTrackImage(track, for: .normal)
        slider.setMaximumTrackImage(track, for: .normal)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.accessibilityIdentifier = identifier
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.value = $value
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        if !slider.isTracking { slider.value = Float(value) }
        slider.accessibilityLabel = label
        slider.accessibilityValue = valueText
    }

    @MainActor final class Coordinator: NSObject {
        var value: Binding<Double>
        init(value: Binding<Double>) { self.value = value }
        @objc func changed(_ slider: UISlider) { value.wrappedValue = Double(slider.value) }
    }
}
