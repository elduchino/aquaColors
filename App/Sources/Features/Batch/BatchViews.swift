import Photos
import SwiftUI
import UIKit

/// Выбор для пачки: «Auto for each» (по умолчанию) или пресет поверх анализа каждого файла.
struct BatchChoiceSheet: View {
    let count: Int
    let onStart: (BatchJob.Choice) -> Void
    let onCancel: () -> Void
    @Environment(PresetLibrary.self) private var presets
    @State private var selectedID: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(title: Text("batch.choice.auto"), subtitle: Text("batch.choice.auto.detail"), id: nil)
                        .accessibilityIdentifier("batch.choice.auto")
                }
                .shellRow()
                Section {
                    ForEach(presets.all) { preset in
                        row(title: Text(verbatim: preset.name), subtitle: nil, id: preset.id)
                            .accessibilityIdentifier("batch.choice.\(preset.id)")
                    }
                } header: {
                    GroupHeader("batch.choice.presets")
                }
                .shellRow()
            }
            .shellList()
            .navigationTitle(Text("batch.choice.title \(count)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel", action: onCancel).accessibilityIdentifier("batch.choice.cancel")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    if let id = selectedID, let preset = presets.preset(id: id) {
                        onStart(.preset(id: preset.id, name: preset.name, params: preset.params))
                    } else {
                        onStart(.auto)
                    }
                } label: {
                    Text("batch.start")
                }
                .buttonStyle(.primary)
                .padding(.horizontal, Spacing.sheet)
                .padding(.vertical, Spacing.xs)
                .background(Palette.background)
                .accessibilityIdentifier("batch.start")
            }
        }
        .presentationDetents([.medium, .large])
        .shellSheet()
    }

    private func row(title: Text, subtitle: Text?, id: String?) -> some View {
        Button {
            selectedID = id
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    title.foregroundStyle(Palette.ink)
                    if let subtitle { subtitle.font(.footnote).foregroundStyle(Palette.ink2) }
                }
                Spacer()
                if selectedID == id {
                    CheckMark()
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selectedID == id ? .isSelected : [])
    }
}

/// S12: очередь пачки — миниатюры, статусы, общий прогресс «4 of 12», Cancel. Затем S13 для всей пачки,
/// полноэкранный прогресс и S14 со сводкой.
struct BatchScreen: View {
    let jobID: UUID
    @Environment(BatchCenter.self) private var center
    @Environment(ProAccess.self) private var pro
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: Sheet?
    @State private var pending: Sheet?
    @State private var showsProgress = false
    // Значения S13 по умолчанию — из настроек S16. В пачке — только Save New (D19).
    @State private var settings = AppSettings.shared.photoExportSettings
    @State private var resolution = AppSettings.shared.videoResolution
    @State private var videoQuality = AppSettings.shared.videoQuality
    @State private var paywall: PaywallRequest?
    @State private var confirmsCancel = false

    enum Sheet: String, Identifiable {
        case options
        case done
        case share
        var id: String { rawValue }
    }

    private var job: BatchJob? { center.job?.id == jobID ? center.job : nil }

    var body: some View {
        VStack(spacing: 0) {
            if let job {
                header(job)
                List(job.items) { item in
                    BatchRow(item: item, progress: item.status == .processing ? center.fileProgress : nil)
                        .listRowBackground(Palette.background)
                        .listRowSeparatorTint(Palette.hairline)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("batch.list")
                footer(job)
            } else {
                ContentUnavailableView("batch.gone", systemImage: "tray")
            }
        }
        .background(Palette.background)
        .foregroundStyle(Palette.ink)
        .navigationTitle(Text("batch.title"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(center.isRunning || job?.isUnfinished == true)
        .toolbar {
            if center.isRunning || job?.isUnfinished == true {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { confirmsCancel = true }
                        .accessibilityIdentifier("batch.cancel")
                }
            }
        }
        .confirmationDialog("batch.cancel.title", isPresented: $confirmsCancel, titleVisibility: .visible) {
            Button("batch.cancel.confirm", role: .destructive) { center.cancel() }
                .accessibilityIdentifier("batch.cancel.confirm")
            Button("batch.cancel.keep", role: .cancel) {}
        } message: {
            Text("batch.cancel.message")
        }
        .sheet(item: $sheet, onDismiss: sheetDismissed) { sheet in
            switch sheet {
            case .options: optionsSheet
            case .done: doneSheet
            case .share:
                ShareSheet(items: center.savedFiles) { self.sheet = nil }
                    .presentationDetents([.medium, .large])
            }
        }
        .fullScreenCover(isPresented: $showsProgress, onDismiss: sheetDismissed) {
            if let job {
                ExportProgressView(title: "export.progress.batch", progress: job.progress(current: center.fileProgress),
                                   fileName: progressName(job), counter: String(localized: "batch.counter \(job.currentNumber) \(job.items.count)"),
                                   onCancel: { center.cancel() })
            }
        }
        .onAppear(perform: syncPresentation)
        .onChange(of: center.job?.phase) { _, _ in syncPresentation() }
        .onDisappear {
            if !center.isRunning, job?.isUnfinished != true { center.close() }
        }
    }

    // MARK: Шапка и низ

    private func header(_ job: BatchJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(phaseTitle(job)).font(Typography.display(24)).foregroundStyle(Palette.ink)
                Spacer()
                Text(verbatim: String(localized: "batch.counter \(job.currentNumber) \(job.items.count)"))
                    .font(Typography.data(17))
                    .foregroundStyle(Palette.ink2)
                    .accessibilityIdentifier("batch.counter")
            }
            ProgressView(value: job.progress(current: center.fileProgress))
                .tint(Palette.ink)
                .accessibilityIdentifier("batch.progress")
        }
        .padding(.horizontal, Spacing.screen)
        .padding(.vertical, Spacing.s)
    }

    @ViewBuilder
    private func footer(_ job: BatchJob) -> some View {
        switch job.phase {
        case .cancelled, .finished:
            Button {
                dismiss()
            } label: {
                Text("export.done.done")
            }
            .buttonStyle(.primary)
            .padding(Spacing.screen)
            .accessibilityIdentifier("batch.done")
        case .awaitingExport:
            Button {
                sheet = .options
            } label: {
                Text("batch.export")
            }
            .buttonStyle(.primary)
            .padding(Spacing.screen)
            .accessibilityIdentifier("batch.export")
        default:
            EmptyView()
        }
    }

    private func phaseTitle(_ job: BatchJob) -> LocalizedStringKey {
        switch job.phase {
        case .analyzing: "batch.phase.analyzing"
        case .awaitingExport: "batch.phase.ready"
        case .exporting: "batch.phase.exporting"
        case .finished: "batch.phase.finished"
        case .cancelled: "batch.phase.cancelled"
        }
    }

    private func progressName(_ job: BatchJob) -> String {
        guard let item = job.items.first(where: { $0.status == .processing }) else { return "" }
        return BatchRow.filename(item.assetID) ?? ""
    }

    // MARK: S13 / S14

    private var optionsSheet: some View {
        let job = job
        let estimate = job.map { FileSizeText.approximate($0.estimatedBytes(settings: settings, resolution: resolution, videoQuality: videoQuality)) }
        let count = job?.items.filter { $0.status == .done }.count ?? 0
        let maxShortSide = job?.items.compactMap { $0.video?.shortSide }.max() ?? 0
        return ExportOptionsView(
            content: .init(hasPhotos: job?.hasPhotos ?? false, hasVideos: job?.hasVideos ?? false,
                           destination: "export.destination.mixed", formats: PhotoExportFormat.available,
                           resolutions: VideoResolution.options(shortSide: maxShortSide), estimate: estimate,
                           isHDR: job?.items.contains { $0.video?.isHDR == true } ?? false, isFree: !pro.isPro, watermarkPreview: nil, isWorking: false,
                           estimateCaption: String(localized: "batch.estimate.caption \(count)")),
            settings: $settings, resolution: $resolution, videoQuality: $videoQuality,
            onSave: {
                center.beginExport(settings: settings, resolution: resolution, videoQuality: videoQuality)
                sheet = nil
            },
            onShare: {
                // Пачка: Share — после сохранения, на S14 (файлы те же).
                center.beginExport(settings: settings, resolution: resolution, videoQuality: videoQuality)
                sheet = nil
            },
            onCancel: { sheet = nil },
            onRemoveWatermark: { paywall = pro.gate(.removeWatermark) {} })
        .presentationDetents([.large])
        .paywallSheet($paywall)
    }

    private var doneSheet: some View {
        let job = job
        let saved = job?.savedCount ?? 0
        let skipped = job?.skipped ?? []
        var summary = String(localized: "batch.summary.saved \(saved)")
        if !skipped.isEmpty { summary += ", " + String(localized: "batch.summary.skipped \(skipped.count)") }
        if let cancelled = job?.cancelledCount, cancelled > 0 {
            summary += ", " + String(localized: "batch.summary.cancelled \(cancelled)")
        }
        let details = skipped.map { entry in
            "\(BatchRow.filename(entry.assetID) ?? "—"): \(entry.reason.failure.shortReason)"
        }
        return ExportDoneView(thumbnail: center.summaryThumbnail, headline: saved > 0 ? "export.done.saved" : "batch.summary.none",
                              summary: summary, details: details, isFree: !pro.isPro, canShare: !center.savedFiles.isEmpty,
                              onShare: { sheet = nil; pending = .share },
                              onEditAnother: { sheet = nil; dismiss() },
                              onDone: { sheet = nil; dismiss() },
                              onRemoveWatermark: { paywall = pro.gate(.removeWatermark) {} })
        .paywallSheet($paywall)
    }

    /// Листы по фазе: после анализа — S13 сам, экспорт — полноэкранный прогресс, конец — S14.
    private func syncPresentation() {
        guard let job else { return }
        switch job.phase {
        case .awaitingExport:
            present(.options)
        case .exporting:
            if sheet == nil { showsProgress = true } else { sheet = nil }
        case .finished:
            if job.items.contains(where: { $0.outputName != nil }) || !job.skipped.isEmpty {
                let first = job.items.first { $0.status == .done }?.assetID
                Task {
                    // Миниатюра S14 — исходник первого сохранённого файла; лист — после неё.
                    if center.summaryThumbnail == nil { center.summaryThumbnail = await BatchRow.loadThumbnail(first, side: 300) }
                    present(.done)
                }
            }
        case .analyzing, .cancelled:
            showsProgress = false
        }
    }

    private func present(_ next: Sheet) {
        if showsProgress {
            pending = next
            showsProgress = false
        } else if sheet != nil {
            if sheet != next { pending = next; sheet = nil }
        } else {
            sheet = next
        }
    }

    private func sheetDismissed() {
        if let next = pending {
            pending = nil
            sheet = next
        } else if job?.phase == .exporting, center.isRunning {
            showsProgress = true
        }
    }
}

/// Строка очереди: миниатюра, имя файла, статус.
struct BatchRow: View {
    let item: BatchJob.Item
    let progress: Double?
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Palette.surface
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                }
                if item.isVideo {
                    Image(systemName: "video.fill").font(.caption2).foregroundStyle(.white)
                        .padding(3).background(.black.opacity(0.5), in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(2)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: Radius.thumbnail))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: Self.filename(item.assetID) ?? "—").font(.subheadline).lineLimit(1).truncationMode(.middle)
                status
            }
            Spacer()
            statusIcon
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("batch.row")
        .task(id: item.assetID) { thumbnail = await Self.loadThumbnail(item.assetID, side: 52) }
    }

    @ViewBuilder
    private var status: some View {
        switch item.status {
        case .waiting: Text("batch.status.waiting").font(.caption).foregroundStyle(Palette.ink2)
        case .processing:
            if let progress {
                ProgressBar(value: progress, height: 4).frame(maxWidth: 140)
            } else {
                Text("batch.status.processing").font(.caption).foregroundStyle(Palette.ink2)
            }
        case .done: Text("batch.status.done").font(.caption).foregroundStyle(Palette.ink2)
        case .failed(let reason):
            Text(verbatim: String(localized: "batch.status.failed") + ": " + reason.failure.shortReason)
                .font(.caption).foregroundStyle(Palette.warning)
        case .cancelled: Text("batch.status.cancelled").font(.caption).foregroundStyle(Palette.ink2)
        case .notProcessed: Text("batch.status.notProcessed").font(.caption).foregroundStyle(Palette.warning)
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch item.status {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
        case .processing: ProgressView()
        default: EmptyView()
        }
    }

    static func filename(_ assetID: String) -> String? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return nil }
        return PHAssetResource.assetResources(for: asset).first?.originalFilename
    }

    static func loadThumbnail(_ assetID: String?, side: CGFloat) async -> UIImage? {
        guard let assetID,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        let scale = UITraitCollection.current.displayScale
        let size = CGSize(width: side * scale, height: side * scale)
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options,
                                                  resultHandler: imageHandler(continuation))
        }
    }

    /// Обработчик PhotoKit вызывается на его очереди — не `@MainActor`.
    private nonisolated static func imageHandler(
        _ continuation: CheckedContinuation<UIImage?, Never>
    ) -> @Sendable (UIImage?, [AnyHashable: Any]?) -> Void {
        { image, _ in continuation.resume(returning: image) }
    }
}
