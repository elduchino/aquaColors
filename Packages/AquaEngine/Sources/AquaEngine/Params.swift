/// Значения всех инструментов для одного кадра.
///
/// Любое записанное значение ограничивается диапазоном инструмента и округляется
/// до 0.01. NaN заменяется значением по умолчанию.
public struct Params: Hashable, Sendable {
    /// Хранятся только значения, отличные от значения по умолчанию.
    private var values: [Tool: Double] = [:]

    /// Нейтральные значения: кадр не меняется.
    public init() {}

    public subscript(tool: Tool) -> Double {
        get { values[tool] ?? tool.defaultValue }
        set {
            let value = Self.normalized(newValue, for: tool)
            values[tool] = value == tool.defaultValue ? nil : value
        }
    }

    public mutating func reset(_ tool: Tool) {
        values[tool] = nil
    }

    private static func normalized(_ value: Double, for tool: Tool) -> Double {
        guard !value.isNaN else { return tool.defaultValue }
        let clamped = min(max(value, tool.range.lowerBound), tool.range.upperBound)
        return (clamped * 100).rounded() / 100
    }
}
