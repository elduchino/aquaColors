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
                            Label {
                                Text(content.destination).foregroundStyle(Palette.ink)
                            } icon: {
                                Image(systemName: "plus.square.on.square").foregroundStyle(Palette.ink2)
                            }
                            Spacer()
                            CheckMark()
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isSelected)
                        .accessibilityIdentifier("export.destination")
                    }
                } header: {
                    GroupHeader("export.destination")
                } footer: {
                    if content.offersEditExisting, destination.wrappedValue == .editExisting {
                        Text("export.editExisting.footer")
                    }
                }
                .shellRow()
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
                                Text(verbatim: "\(Int((settings.quality * 100).rounded())) %").font(Typography.data(17))
                            }
                            .accessibilityIdentifier("export.quality")
                        }
                    } header: {
                        GroupHeader("export.photo")
                    } footer: {
                        if settings.format.isLossy { Text("export.quality.footer") }
                    }
                    .shellRow()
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
                        GroupHeader("export.video")
                    } footer: {
                        if content.isHDR { Text("export.hdr") }
                    }
                    .shellRow()
                }
                Section {
                    LabeledContent("export.size") {
                        if let estimate = content.estimate {
                            Text(verbatim: estimate).font(Typography.data(17))
                        } else {
                            ProgressView()
                        }
                    }
                    .accessibilityIdentifier("export.size")
                } footer: {
                    if let caption = content.estimateCaption { Text(verbatim: caption) }
                }
                .shellRow()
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
                            .fontWeight(.semibold)
                            .foregroundStyle(Palette.ink)
                            .accessibilityIdentifier("export.removeWatermark")
                    } header: {
                        GroupHeader("export.watermark")
                    } footer: {
                        Text("export.watermark.footer")
                    }
                    .shellRow()
                }
                Section {
                    Label("export.metadata", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(Palette.ink2)
                }
                .shellRow()
            }
            .shellList()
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
                VStack(spacing: Spacing.xs) {
                    Button(action: onSave) {
                        ZStack {
                            Text("export.save").opacity(content.isWorking ? 0 : 1)
                            if content.isWorking { ProgressView().tint(Palette.onAccent) }
                        }
                    }
                    .buttonStyle(.primary)
                    .disabled(content.isWorking)
                    .accessibilityIdentifier("export.save")
                    Button(action: onShare) {
                        Text("export.share")
                    }
                    .buttonStyle(.secondary)
                    .disabled(content.isWorking)
                    .accessibilityIdentifier("export.share")
                }
                .padding(.horizontal, Spacing.sheet)
                .padding(.vertical, Spacing.xs)
                .background(Palette.background)
            }
        }
        .interactiveDismissDisabled(content.isWorking)
        .shellSheet()
    }

    private var editsOriginal: Bool { content.offersEditExisting && destination.wrappedValue == .editExisting }

    private func destinationRow(_ title: LocalizedStringKey, systemImage: String, mode: PhotoSaveMode, identifier: String) -> some View {
        Button {
            destination.wrappedValue = mode
        } label: {
            HStack {
                Label {
                    Text(title).foregroundStyle(Palette.ink)
                } icon: {
                    Image(systemName: systemImage).foregroundStyle(Palette.ink2)
                }
                Spacer()
                if destination.wrappedValue == mode {
                    CheckMark()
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
        VStack(alignment: .leading, spacing: Spacing.s) {
            Spacer()
            Text(title).font(Typography.title).foregroundStyle(Palette.ink2)
            Text(verbatim: "\(Int((min(max(progress, 0), 1) * 100).rounded(.down))) %")
                .font(Typography.progress)
                .foregroundStyle(Palette.ink)
                .accessibilityIdentifier("export.progress.percent")
            ProgressBar(value: progress, height: 6)
            HStack {
                Text(verbatim: fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("export.progress.file")
                Spacer(minLength: Spacing.s)
                if let counter {
                    Text(verbatim: counter).font(Typography.data())
                }
            }
            .font(.footnote)
            .foregroundStyle(Palette.ink2)
            Spacer()
            Button(role: .cancel, action: onCancel) {
                Text("common.cancel")
            }
            .buttonStyle(.secondary)
            .accessibilityIdentifier("export.progress.cancel")
        }
        .padding(.horizontal, Spacing.l)
        .padding(.bottom, Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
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
            VStack(alignment: .leading, spacing: Spacing.s) {
                Group {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: Radius.thumbnail))
                    } else {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Palette.accent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 300)
                .accessibilityLabel(Text("export.done.thumbnail"))
                .accessibilityIdentifier("export.done.thumbnail")
                Text(headline)
                    .font(Typography.display(28))
                    .foregroundStyle(Palette.ink)
                .padding(.top, Spacing.xs)
                .accessibilityIdentifier("export.done.title")
                if let summary {
                    Text(verbatim: summary)
                        .font(Typography.title)
                        .foregroundStyle(Palette.ink)
                        .accessibilityIdentifier("export.done.summary")
                }
                ForEach(details, id: \.self) { line in
                    Text(verbatim: line).font(.footnote).foregroundStyle(Palette.ink2)
                }
                if isFree {
                    Button("export.watermark.remove", action: onRemoveWatermark)
                        .buttonStyle(.text)
                        .font(.subheadline)
                        .accessibilityIdentifier("export.done.removeWatermark")
                }
                VStack(spacing: Spacing.xs) {
                    Button(action: onShare) {
                        Label("export.share.short", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.secondary)
                    .disabled(!canShare)
                    .accessibilityIdentifier("export.done.share")
                    Button(action: onEditAnother) {
                        Text("export.done.editAnother")
                    }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("export.done.editAnother")
                    Button(action: onDone) {
                        Text("export.done.done")
                    }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("export.done.done")
                }
                .padding(.top, Spacing.m)
            }
            .padding(Spacing.l)
        }
        .background(Palette.background)
        .presentationDetents([.large])
        .shellSheet()
        .interactiveDismissDisabled()
        .accessibilityIdentifier("export.done")
    }
}

/// Ошибка сохранения: что случилось (заголовок) и что делать (текст), Retry, Open Settings, Cancel. Правки не теряются.
struct ExportFailureView: View {
    let failure: ExportFailure
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Label {
                Text(failure.title).foregroundStyle(Palette.ink)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
            }
            .font(Typography.display(24))
            Text(verbatim: failure.message).font(Typography.callout).foregroundStyle(Palette.ink)
            Text("export.failure.editsKept").font(.footnote).foregroundStyle(Palette.ink2)
            Spacer(minLength: Spacing.s)
            Button(action: onRetry) {
                Text("export.retry")
            }
            .buttonStyle(.primary)
            .accessibilityIdentifier("export.retry")
            if failure.offersSettings {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Text("gallery.openSettings")
                }
                .buttonStyle(.secondary)
                .accessibilityIdentifier("export.openSettings")
            }
            Button("common.cancel", role: .cancel, action: onCancel)
                .buttonStyle(.text)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("export.failure.cancel")
        }
        .padding(Spacing.l)
        .presentationDetents([.medium, .large])
        .shellSheet()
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
