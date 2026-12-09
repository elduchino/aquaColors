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

/// Сессия правок файла хранит `Params` (этап 3). Кодируется словарём `Tool.rawValue → значение`
/// только для значений, отличных от нейтральных; неизвестные ключи (инструмент из будущей версии)
/// пропускаются, значения при чтении снова ограничиваются диапазоном.
extension Params: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: Double].self)
        self.init()
        for (key, value) in raw {
            if let tool = Tool(rawValue: key) { self[tool] = value }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        var raw: [String: Double] = [:]
        for (tool, value) in values { raw[tool.rawValue] = value }
        try container.encode(raw)
    }
}
