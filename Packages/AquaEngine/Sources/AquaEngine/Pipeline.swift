import CoreImage

/// `CIImage` + `Params` → `CIImage`. Один и тот же код для фото и кадра видео.
///
/// Это заготовка: сами фильтры появятся на этапе 1, пока кадр возвращается без изменений.
public struct Pipeline: Sendable {
    /// Порядок применения фильтров (раздел 8 ТЗ). Не зависит от порядка касаний.
    public static let order: [Tool] = [
        .colorCorrection,
        .exposure,
        .highlights,
        .shadows,
        .blackPoint,
        .contrast,
        .brightness,
        .hue,
        .saturation,
        .sharpness,
        .vignette,
    ]

    public init() {}

    /// Инструменты, которые изменят кадр, в порядке применения.
    /// Нейтральные пропускаются, чтобы оригинал оставался пиксель-в-пиксель.
    public func activeStages(for params: Params) -> [Tool] {
        Self.order.filter { params[$0] != $0.defaultValue }
    }

    public func apply(_ params: Params, to image: CIImage) -> CIImage {
        activeStages(for: params).reduce(image) { result, tool in
            filtered(result, with: tool, value: params[tool])
        }
    }

    private func filtered(_ image: CIImage, with tool: Tool, value: Double) -> CIImage {
        image // TODO: этап 1 — фильтр для каждого инструмента.
    }
}
