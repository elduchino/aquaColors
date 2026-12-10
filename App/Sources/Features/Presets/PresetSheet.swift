import AquaEngine
import SwiftUI

/// S11 «Select filter preset» — нижний лист по кнопке Presets: Original (Default), стартовые, свои; текущий отмечен.
/// Тап применяет пресет сразу и закрывает лист. Add Preset, Cancel. Долгое нажатие на свой — Rename / Duplicate /
/// Delete (с подтверждением), на стартовый — только Duplicate. Лимит Free — заглушка paywall.
struct PresetSheet: View {
    let library: PresetLibrary
    /// Текущий пресет файла; `nil` — Original (Default).
    let currentID: String?
    /// Значения инструментов сейчас — их сохраняет Add Preset.
    let currentParams: Params
    let thumbnail: () async -> UIImage?
    let onApply: (Preset?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isAdding = false
    @State private var renaming: Preset?
    @State private var renameText = ""
    @State private var deleting: Preset?
    @State private var paywall: PaywallReason?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(title: Text("preset.original"), id: nil, identifier: "preset.original") {
                        apply(nil)
                    }
                    ForEach(library.all) { preset in
                        row(title: Text(verbatim: preset.name), id: preset.id, identifier: "preset.\(preset.id)") {
                            apply(preset)
                        }
                        .contextMenu { menu(for: preset) }
                    }
                }
                Section {
                    Button {
                        addTapped()
                    } label: {
                        Label("preset.add", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("preset.add")
                }
            }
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
                } onPaywall: {
                    paywall = .presetLimit
                }
            }
        }
        .presentationDetents([.medium, .large])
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
        .sheet(item: $paywall) { PaywallStubSheet(reason: $0) }
    }

    private func row(title: Text, id: String?, identifier: String, action: @escaping () -> Void) -> some View {
        let isCurrent = id == currentID
        return Button(action: action) {
            HStack {
                title.foregroundStyle(Color.primary)
                Spacer()
                if isCurrent {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier(identifier)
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
        if case .paywall(let reason) = library.addDecision {
            paywall = reason
        } else {
            isAdding = true
        }
    }

    private func duplicate(_ preset: Preset) {
        do {
            try library.duplicate(id: preset.id)
        } catch PresetError.paywall {
            paywall = .presetLimit
        } catch {}
    }
}

/// Add Preset: поле Name (1–40 символов, обязательно), миниатюра текущего кадра «до / после», Save / Cancel.
/// Сохраняются значения всех 11 инструментов.
struct AddPresetView: View {
    let library: PresetLibrary
    let params: Params
    let thumbnail: () async -> UIImage?
    let onSaved: (Preset) -> Void
    let onPaywall: () -> Void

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
                Text("preset.name")
            } footer: {
                Text(verbatim: "\(name.trimmingCharacters(in: .whitespacesAndNewlines).count)/\(PresetLibrary.nameLimit)")
                    .monospacedDigit()
            }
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
        }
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
            onPaywall()
        } catch {}
    }
}
