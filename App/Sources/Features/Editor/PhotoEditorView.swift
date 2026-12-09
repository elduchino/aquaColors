import AquaEngine
import AquaVideo
import SwiftData
import SwiftUI

/// Вход в редактор фото из галереи: создаёт модель с хранилищем сессий SwiftData.
struct PhotoEditorScreen: View {
    let assetID: String
    @Environment(\.modelContext) private var modelContext
    @State private var controller: PhotoEditorController?

    var body: some View {
        Group {
            if let controller {
                PhotoEditorView(controller: controller)
            } else {
                Color.black.toolbar(.hidden, for: .navigationBar)
            }
        }
        .onAppear {
            if controller == nil {
                controller = PhotoEditorController(
                    model: EditorModel(assetID: assetID, store: SwiftDataSessionStore(context: modelContext)))
            }
        }
    }
}

/// S08 (фото) + S10: шапка, кадр, лента инструментов, ползунок; режим «Оригинал» с Revert (D11).
/// Редактор всегда тёмный.
struct PhotoEditorView: View {
    @State var controller: PhotoEditorController
    @State private var stub: StubFeature?
    @State private var exposureInput: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale

    private var model: EditorModel { controller.model }

    var body: some View {
        VStack(spacing: 0) {
            AppHeader(trailing: [
                .init(systemImage: "square.and.arrow.down", label: "header.export", identifier: "header.export",
                      isEnabled: model.phase == .ready) { stub = .export },
                .init(systemImage: "square.grid.3x3", label: "editor.backToGallery", identifier: "editor.back") {
                    model.leaveTapped()
                },
            ]) { stub = $0 }
            canvas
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
        .sheet(item: $stub) { StubSheet(feature: $0) }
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
        .onChange(of: model.edit) { _, _ in controller.render() }
        .onChange(of: model.isClosed) { _, closed in if closed { dismiss() } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.autosave() }
        }
        .onDisappear {
            // Уход без кнопки сетки (например, системный жест) не теряет правки.
            if !model.isClosed { model.autosave() }
            controller.stop()
        }
    }

    // MARK: Кадр

    private var canvas: some View {
        GeometryReader { proxy in
            ZStack {
                PhotoCanvas(renderer: controller.renderer, frameToken: controller.frameToken, compare: model.compare,
                            showsOriginal: model.showsOriginal,
                            onHold: { model.isHolding = $0 },
                            onSplit: { model.setSplit($0) })
                overlay
            }
            .onAppear {
                controller.start(fitPixels: CGSize(width: proxy.size.width * displayScale, height: proxy.size.height * displayScale))
            }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .loading:
            ProgressView().tint(.white).controlSize(.large)
        case .analyzing:
            Label("editor.analyzing", systemImage: "wand.and.stars")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.black.opacity(0.65), in: Capsule())
                .foregroundStyle(.white)
                .overlay(alignment: .bottom) { ProgressView().tint(.white).offset(y: 34) }
                .accessibilityIdentifier("editor.analyzing")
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
                stub = .presets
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
        case .original: "photo"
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
        switch prompt {
        case .resetToAuto: Text("editor.prompt.resetToAuto.message")
        case .revert: Text("editor.prompt.revert.message")
        case .leave: Text("editor.prompt.leave.message")
        case .resume: Text("editor.prompt.resume.message")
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
