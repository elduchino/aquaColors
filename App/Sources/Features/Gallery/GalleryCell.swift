import Photos
import SwiftUI

/// Квадратная миниатюра без зазоров: оригинальные цвета, у видео — длительность в правом нижнем углу,
/// в режиме выбора — чекбокс. Тап — открыть или отметить, долгий тап — режим выбора.
struct GalleryCell: View {
    let model: GalleryModel
    let index: Int
    let side: CGFloat
    /// Ревизия выборки: при изменении библиотеки ассет по индексу перечитывается.
    let revision: Int
    let open: (MediaRoute) -> Void

    @State private var image: UIImage?
    @State private var loadedID: String?

    var body: some View {
        let asset = model.asset(at: index)
        let id = asset?.localIdentifier
        let isSelected = id.map(model.selection.contains) ?? false
        ZStack(alignment: .bottomTrailing) {
            Palette.surface
            if let image, loadedID == id {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipped()
            }
            if let asset, asset.mediaType == .video {
                Text(verbatim: DurationText.string(asset.duration))
                    .font(Typography.data(13))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            if isSelected {
                Color.black.opacity(0.15)
            }
            if model.selection.isActive {
                SelectionMark(isSelected: isSelected)
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .frame(width: side, height: side)
        .clipped()
        .overlay {
            if isSelected { Rectangle().strokeBorder(Palette.accent, lineWidth: Line.selection) }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard let asset else { return }
            if let route = model.tap(asset) { open(route) }
        }
        .onLongPressGesture(minimumDuration: 0.4) {
            guard let asset else { return }
            withAnimation(.snappy) { model.longPress(asset) }
        }
        .onAppear { model.cellAppeared(index) }
        .task(id: TaskKey(id: id, side: side)) {
            guard let asset else { return }
            if loadedID != asset.localIdentifier { image = nil }
            for await thumbnail in model.thumbnails(for: asset) {
                image = thumbnail
                loadedID = asset.localIdentifier
                LaunchMetrics.firstThumbnailShown()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(asset))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("gallery.cell.\(index)")
    }

    private struct TaskKey: Hashable {
        let id: String?
        let side: CGFloat
    }

    private func accessibilityLabel(_ asset: PHAsset?) -> Text {
        guard let asset else { return Text(verbatim: "") }
        let date = asset.creationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        if asset.mediaType == .video {
            return Text("gallery.cell.video \(DurationText.string(asset.duration)) \(date)")
        }
        return Text("gallery.cell.photo \(date)")
    }
}
