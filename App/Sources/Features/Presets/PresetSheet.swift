import AquaEngine
import SwiftUI

/// S11 «Select filter preset» — нижний лист по кнопке Presets: Original (Default), стартовые, свои; текущий отмечен.
/// Тап применяет пресет сразу и закрывает лист. Add Preset, Cancel. Долгое нажатие на свой — Rename / Duplicate /
/// Delete (с подтверждением), на стартовый — только Duplicate. Лимит Free — paywall S17, после покупки действие продолжается.
struct PresetSheet: View {
    let library: PresetLibrary
    /// Текущий пресет файла; `nil` — Original (Default).
    let currentID: String?
    /// Значения инструментов сейчас — их сохраняет Add Preset.
    let currentParams: Params
    /// Анализ, по которому построены миниатюры; читается в `body`, чтобы лист видел изменения.
    /// `autoParams` из него — миниатюра Original (Default).
    var sourceKey: () -> PresetPreviewKey = { PresetPreviewKey() }
    /// Номер исходного кадра; читается только в задаче миниатюр (не перерисовывать лист на каждом кадре).
    var sourceFrame: () -> Int = { 0 }
    /// Миниатюры на текущем кадре (тем же `Pipeline`, маленькие копии, асинхронно).
    var previews: ([Params]) async -> [UIImage?] = { $0.map { _ in nil } }
    let thumbnail: () async -> UIImage?
    let onApply: (Preset?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isAdding = false
    @State private var renaming: Preset?
    @State private var renameText = ""
    @State private var deleting: Preset?
    @State private var paywall: PaywallRequest?
    /// Миниатюры по идентификатору пресета; Original (Default) — ключ "".
    @State private var images: [String: UIImage] = [:]

    private struct PreviewRequest: Equatable {
        var key: PresetPreviewKey
        var presets: [String]
    }

    var body: some View {
        let request = PreviewRequest(key: sourceKey(), presets: library.all.map(\.id))
        return NavigationStack {
            ScrollViewReader { reader in
            List {
                Section {
                    row(title: Text("preset.original"), id: nil, image: images[""], identifier: "preset.original") {
                        apply(nil)
                    }
                    .id("")
                    ForEach(library.all) { preset in
                        row(title: Text(verbatim: preset.name), id: preset.id, image: images[preset.id], identifier: "preset.\(preset.id)") {
                            apply(preset)
                        }
                        .id(preset.id)
                        .contextMenu { menu(for: preset) }
                    }
                }
                .shellRow()
            }
            // Текущий пресет (и только что добавленный) — в видимой части листа.
            .onAppear { reader.scrollTo(currentID ?? "", anchor: .center) }
            }
            .shellList()
            .safeAreaInset(edge: .bottom) {
                Button {
                    addTapped()
                } label: {
                    Label("preset.add", systemImage: "plus")
                }
                .buttonStyle(.secondary)
                .padding(.horizontal, Spacing.sheet)
                .padding(.vertical, Spacing.xs)
                .background(Palette.background)
                .accessibilityIdentifier("preset.add")
            }
            .task(id: request) { await followSource(autoParams: request.key.autoParams) }
            .navigationTitle("preset.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                        .accessibilityIdentifier("preset.cancel")
                }
            }
            .navigationDestination(isPresented: $isAdding) {
                AddPresetView(library: library, params: currentParams, thumbnail: thumbnail) { preset in
                    // Новый пресет = текущие значения: он и становится текущим.
                    apply(preset)
                } onPaywall: { retry in
                    paywall = library.gateAdd(perform: retry)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .shellSheet()
        .alert("preset.rename.title", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("preset.name.placeholder", text: $renameText)
                .accessibilityIdentifier("preset.rename.field")
            Button("preset.rename.save") {
                if let renaming { try? library.rename(id: renaming.id, to: renameText) }
                renaming = nil
            }
            .disabled(PresetLibrary.validatedName(renameText) == nil)
            Button("common.cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("preset.name.rule")
        }
        .confirmationDialog("preset.delete.title", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { preset in
            Button("preset.delete", role: .destructive) {
                try? library.delete(id: preset.id)
                deleting = nil
            }
            .accessibilityIdentifier("preset.delete.confirm")
            Button("common.cancel", role: .cancel) { deleting = nil }
        } message: { preset in
            Text("preset.delete.message \(preset.name)")
        }
        .paywallSheet($paywall)
    }

    private func row(title: Text, id: String?, image: UIImage?, identifier: String, action: @escaping () -> Void) -> some View {
        let isCurrent = id == currentID
        return Button(action: action) {
            HStack(spacing: Spacing.s) {
                ZStack {
                    Palette.raised
                    if let image { Image(uiImage: image).resizable().scaledToFill() }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: Radius.thumbnail - 2))
                .padding(3)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: Radius.thumbnail + 1).strokeBorder(Palette.accent, lineWidth: Line.selection)
                    }
                }
                .accessibilityHidden(true)
                title.foregroundStyle(Palette.ink)
                Spacer()
                if isCurrent {
                    CheckMark()
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    /// Строит миниатюры и перестраивает их, когда сменился исходный кадр. Смена кадра не отменяет идущий
    /// рендер: при медленном рендере во время воспроизведения миниатюры иначе не появились бы вовсе.
    private func followSource(autoParams: Params) async {
        while !Task.isCancelled {
            let frame = sourceFrame()
            await loadPreviews(autoParams: autoParams)
            while !Task.isCancelled, sourceFrame() == frame {
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Миниатюры всех пресетов одним проходом в фоне; лента и лист не ждут. При перестройке старые видны,
    /// пока не готовы новые.
    private func loadPreviews(autoParams: Params) async {
        let presets = library.all
        let keys = [""] + presets.map(\.id)
        let params = [autoParams] + presets.map(\.params)
        let rendered = await previews(params)
        guard !Task.isCancelled else { return }
        var result = images.filter { keys.contains($0.key) }
        for (key, image) in zip(keys, rendered) { if let image { result[key] = image } }
        images = result
    }

    @ViewBuilder
    private func menu(for preset: Preset) -> some View {
        if !preset.isBuiltIn {
            Button {
                renameText = preset.name
                renaming = preset
            } label: {
                Label("preset.rename", systemImage: "pencil")
            }
        }
        Button {
            duplicate(preset)
        } label: {
            Label("preset.duplicate", systemImage: "plus.square.on.square")
        }
        if !preset.isBuiltIn {
            Button(role: .destructive) {
                deleting = preset
            } label: {
                Label("preset.delete", systemImage: "trash")
            }
        }
    }

    private func apply(_ preset: Preset?) {
        onApply(preset)
        dismiss()
    }

    private func addTapped() {
        paywall = library.gateAdd { isAdding = true }
    }

    private func duplicate(_ preset: Preset) {
        paywall = library.gateAdd { _ = try? library.duplicate(id: preset.id) }
    }
}

/// Add Preset: поле Name (1–40 символов, обязательно), миниатюра текущего кадра «до / после», Save / Cancel.
/// Сохраняются значения всех 11 инструментов.
struct AddPresetView: View {
    let library: PresetLibrary
    let params: Params
    let thumbnail: () async -> UIImage?
    let onSaved: (Preset) -> Void
    /// Лимит Free: paywall, после покупки — повторить сохранение.
    let onPaywall: (@escaping @MainActor () -> Void) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var image: UIImage?
    @FocusState private var focused: Bool

    private var isValid: Bool { PresetLibrary.validatedName(name) != nil }

    var body: some View {
        Form {
            Section {
                TextField("preset.name.placeholder", text: $name)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { save() }
                    .onChange(of: name) { _, value in
                        if value.count > PresetLibrary.nameLimit { name = String(value.prefix(PresetLibrary.nameLimit)) }
                    }
                    .accessibilityIdentifier("preset.name")
            } header: {
                GroupHeader("preset.name")
            } footer: {
                Text(verbatim: "\(name.trimmingCharacters(in: .whitespacesAndNewlines).count)/\(PresetLibrary.nameLimit)")
                    .monospacedDigit()
            }
            .shellRow()
            Section {
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        ProgressView().frame(height: 120)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel(Text("preset.thumbnail"))
                .accessibilityIdentifier("preset.thumbnail")
            } footer: {
                Text("preset.add.footer")
            }
            .shellRow()
        }
        .shellList()
        .navigationTitle("preset.add")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { dismiss() }
                    .accessibilityIdentifier("preset.add.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("preset.save") { save() }
                    .disabled(!isValid)
                    .accessibilityIdentifier("preset.add.save")
            }
        }
        .task {
            focused = true
            image = await thumbnail()
        }
    }

    private func save() {
        do {
            let preset = try library.add(name: name, params: params)
            onSaved(preset)
        } catch PresetError.paywall {
            onPaywall { save() }
        } catch {}
    }
}
