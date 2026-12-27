import SwiftUI
import UIKit

/// S13 — нижний лист параметров экспорта. Используется для одного файла и для пачки (секции по наличию фото / видео).
struct ExportOptionsView: View {
    struct Content {
        var hasPhotos: Bool
        var hasVideos: Bool
        /// Подпись «куда»: Save New Photo / Video / Photos and Videos.
        var destination: LocalizedStringKey
        var formats: [PhotoExportFormat]
        var resolutions: [VideoResolution]
        var estimate: String?
        var isHDR = false
        var isFree: Bool
        var watermarkPreview: UIImage?
        var isWorking: Bool
        /// Подпись под оценкой (пачка: «for N files»).
        var estimateCaption: String?
        /// Фото: можно выбрать Edit Existing (настройка S16, D19).
        var offersEditExisting = false
    }

    let content: Content
    @Binding var settings: PhotoExportSettings
    @Binding var resolution: VideoResolution
    @Binding var videoQuality: VideoQuality
    var destination: Binding<PhotoSaveMode> = .constant(.saveNew)
    let onSave: () -> Void
    let onShare: () -> Void
    let onCancel: () -> Void
    let onRemoveWatermark: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if content.offersEditExisting {
                        destinationRow("settings.save.editExisting", systemImage: "pencil.and.outline", mode: .editExisting,
                                       identifier: "export.destination.editExisting")
                        destinationRow(content.destination, systemImage: "plus.square.on.square", mode: .saveNew,
                                       identifier: "export.destination")
                    } else {
                        HStack {
                            Label(content.destination, systemImage: "plus.square.on.square")
                            Spacer()
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isSelected)
                        .accessibilityIdentifier("export.destination")
                    }
                } header: {
                    Text("export.destination")
                } footer: {
                    if content.offersEditExisting, destination.wrappedValue == .editExisting {
                        Text("export.editExisting.footer")
                    }
                }
                if content.hasPhotos {
                    Section {
                        if !editsOriginal {
                            Picker("export.format", selection: $settings.format) {
                                ForEach(content.formats) { format in
                                    Text(verbatim: format.title).tag(format)
                                }
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("export.format")
                        }
                        if settings.format.isLossy || editsOriginal {
                            LabeledContent("export.quality") {
                                Text(verbatim: "\(Int((settings.quality * 100).rounded())) %").monospacedDigit()
                            }
                            .accessibilityIdentifier("export.quality")
                        }
                    } header: {
                        Text("export.photo")
                    } footer: {
                        if settings.format.isLossy { Text("export.quality.footer") }
                    }
                }
                if content.hasVideos {
                    Section {
                        Picker("export.resolution", selection: $resolution) {
                            ForEach(content.resolutions) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("export.resolution")
                        Picker("export.videoQuality", selection: $videoQuality) {
                            ForEach(VideoQuality.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("export.videoQuality")
                    } header: {
                        Text("export.video")
                    } footer: {
                        if content.isHDR { Text("export.hdr") }
                    }
                }
                Section {
                    LabeledContent("export.size") {
                        if let estimate = content.estimate {
                            Text(verbatim: estimate).monospacedDigit()
                        } else {
                            ProgressView()
                        }
                    }
                    .accessibilityIdentifier("export.size")
                } footer: {
                    if let caption = content.estimateCaption { Text(verbatim: caption) }
                }
                if content.isFree {
                    Section {
                        if let preview = content.watermarkPreview {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 180)
                                .accessibilityLabel(Text("export.watermark.preview"))
                        }
                        Button("export.watermark.remove", action: onRemoveWatermark)
                            .accessibilityIdentifier("export.removeWatermark")
                    } header: {
                        Text("export.watermark")
                    } footer: {
                        Text("export.watermark.footer")
                    }
                }
                Section {
                    Label("export.metadata", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("export.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel", action: onCancel)
                        .disabled(content.isWorking)
                        .accessibilityIdentifier("export.cancel")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button(action: onSave) {
                        ZStack {
                            Text("export.save").opacity(content.isWorking ? 0 : 1)
                            if content.isWorking { ProgressView().tint(.white) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(content.isWorking)
                    .accessibilityIdentifier("export.save")
                    Button(action: onShare) {
                        Text("export.share").frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                    .disabled(content.isWorking)
                    .accessibilityIdentifier("export.share")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled(content.isWorking)
    }

    private var editsOriginal: Bool { content.offersEditExisting && destination.wrappedValue == .editExisting }

    private func destinationRow(_ title: LocalizedStringKey, systemImage: String, mode: PhotoSaveMode, identifier: String) -> some View {
        Button {
            destination.wrappedValue = mode
        } label: {
            HStack {
                Label(title, systemImage: systemImage).foregroundStyle(Color.primary)
                Spacer()
                if destination.wrappedValue == mode {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(destination.wrappedValue == mode ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

extension VideoQuality {
    var title: LocalizedStringKey {
        switch self {
        case .high: "settings.videoQuality.high"
        case .medium: "settings.videoQuality.medium"
        }
    }
}

extension VideoResolution {
    var title: LocalizedStringKey {
        switch self {
        case .original: "export.resolution.original"
        case .p1080: "export.resolution.1080"
        case .p720: "export.resolution.720"
        }
    }
}

/// Полноэкранный прогресс (видео, пачка): проценты, имя текущего файла, Cancel.
struct ExportProgressView: View {
    let title: LocalizedStringKey
    let progress: Double
    let fileName: String
    /// Пачка: «3 of 12».
    var counter: String?
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Text(title).font(.title2.bold())
            Text(verbatim: "\(Int((min(max(progress, 0), 1) * 100).rounded(.down))) %")
                .font(.system(size: 44, weight: .semibold).monospacedDigit())
                .accessibilityIdentifier("export.progress.percent")
            ProgressView(value: min(max(progress, 0), 1))
                .frame(maxWidth: 280)
            if let counter {
                Text(verbatim: counter).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(verbatim: fileName)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 32)
                .accessibilityIdentifier("export.progress.file")
            Spacer()
            Button(role: .cancel, action: onCancel) {
                Text("common.cancel").frame(maxWidth: 240, minHeight: 34)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("export.progress.cancel")
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.progress")
    }
}

/// S14 «Готово»: миниатюра «до / после», «Saved to Photos» (или сводка пачки), Share, Edit another, Done;
/// у Free — строка «Remove the watermark with Pro». Без полноэкранных вставок.
struct ExportDoneView: View {
    let thumbnail: UIImage?
    let headline: LocalizedStringKey
    var summary: String?
    var details: [String] = []
    let isFree: Bool
    let canShare: Bool
    let onShare: () -> Void
    let onEditAnother: () -> Void
    let onDone: () -> Void
    let onRemoveWatermark: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Group {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFit()
                    } else {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 300)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel(Text("export.done.thumbnail"))
                .accessibilityIdentifier("export.done.thumbnail")
                Label {
                    Text(headline)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                .font(.title3.bold())
                    .accessibilityIdentifier("export.done.title")
                if let summary {
                    Text(verbatim: summary)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("export.done.summary")
                }
                ForEach(details, id: \.self) { line in
                    Text(verbatim: line).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if isFree {
                    Button("export.watermark.remove", action: onRemoveWatermark)
                        .font(.footnote)
                        .accessibilityIdentifier("export.done.removeWatermark")
                }
                VStack(spacing: 10) {
                    Button(action: onShare) {
                        Label("export.share.short", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canShare)
                    .accessibilityIdentifier("export.done.share")
                    Button(action: onEditAnother) {
                        Text("export.done.editAnother").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("export.done.editAnother")
                    Button(action: onDone) {
                        Text("export.done.done").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("export.done.done")
                }
                .padding(.top, 6)
            }
            .padding(24)
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled()
        .accessibilityIdentifier("export.done")
    }
}

/// Ошибка сохранения: причина человеческим языком, Retry, Open Settings, Cancel. Правки не теряются.
struct ExportFailureView: View {
    let failure: ExportFailure
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(failure.title).font(.title3.bold()).multilineTextAlignment(.center)
            Text(verbatim: failure.message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text("export.failure.editsKept").font(.footnote).foregroundStyle(.secondary)
            Button(action: onRetry) {
                Text("export.retry").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("export.retry")
            if failure.offersSettings {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Text("gallery.openSettings").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("export.openSettings")
            }
            Button("common.cancel", role: .cancel, action: onCancel)
                .frame(minHeight: 44)
                .accessibilityIdentifier("export.failure.cancel")
        }
        .padding(24)
        .presentationDetents([.medium])
        .accessibilityIdentifier("export.failure")
    }
}

/// Системный шаринг (`UIActivityViewController`). Файлы удаляет владелец листа после закрытия.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    let onFinish: @MainActor @Sendable () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = Self.completion(onFinish)
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}

    private nonisolated static func completion(
        _ onFinish: @escaping @MainActor @Sendable () -> Void
    ) -> UIActivityViewController.CompletionWithItemsHandler {
        { _, _, _, _ in
            Task { @MainActor in onFinish() }
        }
    }
}

/// Листы потока экспорта одного файла: S13, полноэкранный прогресс (видео), S14, ошибка, Share, paywall.
struct ExportFlowModifier: ViewModifier {
    @Bindable var coordinator: ExportCoordinator

    func body(content: Content) -> some View {
        content
            .sheet(item: $coordinator.sheet, onDismiss: coordinator.sheetDismissed) { sheet in
                switch sheet {
                case .options:
                    ExportOptionsView(
                        content: .init(hasPhotos: coordinator.media == .photo, hasVideos: coordinator.media == .video,
                                       destination: coordinator.media == .photo ? "export.destination.photo" : "export.destination.video",
                                       formats: coordinator.photoFormats, resolutions: coordinator.resolutions,
                                       estimate: coordinator.estimateText, isHDR: coordinator.videoFacts?.isHDR ?? false,
                                       isFree: coordinator.isFree, watermarkPreview: coordinator.watermarkPreview,
                                       isWorking: coordinator.isWorking, offersEditExisting: coordinator.offersEditExisting),
                        settings: $coordinator.photoSettings, resolution: $coordinator.resolution,
                        videoQuality: $coordinator.videoQuality, destination: $coordinator.destination,
                        onSave: coordinator.save, onShare: coordinator.share,
                        onCancel: { coordinator.sheet = nil },
                        onRemoveWatermark: coordinator.showWatermarkPaywall)
                    .presentationDetents([.large])
                    .paywallSheet($coordinator.paywall)
                    .alert("export.editExisting.confirm.title", isPresented: $coordinator.confirmsEditExisting) {
                        Button("export.editExisting.confirm.replace") { coordinator.confirmEditExisting() }
                            .accessibilityIdentifier("export.editExisting.confirm")
                        Button("common.cancel", role: .cancel) {}
                    } message: {
                        Text("export.editExisting.confirm.message")
                    }
                case .done:
                    ExportDoneView(thumbnail: coordinator.thumbnail,
                                   headline: coordinator.replacedOriginal ? "export.done.originalUpdated" : "export.done.saved",
                                   isFree: coordinator.isFree, canShare: true,
                                   onShare: coordinator.shareSaved, onEditAnother: coordinator.editAnother,
                                   onDone: { coordinator.sheet = nil }, onRemoveWatermark: coordinator.showWatermarkPaywall)
                    .paywallSheet($coordinator.paywall)
                case .failure:
                    ExportFailureView(failure: coordinator.failure ?? .other(""), onRetry: coordinator.retry,
                                      onCancel: { coordinator.sheet = nil })
                case .share:
                    ShareSheet(items: coordinator.shareURLs) { coordinator.sheet = nil }
                        .presentationDetents([.medium, .large])
                }
            }
            .fullScreenCover(isPresented: $coordinator.showsProgress, onDismiss: coordinator.progressDismissed) {
                ExportProgressView(title: "export.progress.video", progress: coordinator.progress,
                                   fileName: coordinator.fileName, onCancel: coordinator.cancelExport)
            }
            .paywallSheet(Binding(get: { coordinator.sheet == nil ? coordinator.paywall : nil },
                                  set: { coordinator.paywall = $0 }))
    }
}
