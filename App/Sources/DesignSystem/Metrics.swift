import SwiftUI

/// Отступы (шаг 4 pt), радиусы по иерархии, толщины линий, размеры касания (docs/design/plan.md, раздел 4).
enum Spacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 24
    static let xl: CGFloat = 32
    static let xxl: CGFloat = 48
    /// Поля экрана и листов.
    static let screen: CGFloat = 16
    static let sheet: CGFloat = 20
}

/// Чем крупнее и «ближе к системе» объект, тем больше радиус; кадр — без скругления.
enum Radius {
    static let frame: CGFloat = 0
    /// Метки на кадре (Example, 1080p preview, Original).
    static let tag: CGFloat = 6
    /// Миниатюры пресетов, S14, очередь пачки.
    static let thumbnail: CGFloat = 12
    /// Группы в листах, блок тарифа.
    static let group: CGFloat = 20
}

enum Line {
    static let outline: CGFloat = 1.5
    static let split: CGFloat = 2
    static let selection: CGFloat = 3
}

enum Size {
    static let touch: CGFloat = 44
    static let button: CGFloat = 54
    static let tool: CGFloat = 48
    static let toolStep: CGFloat = 60
    static let splitKnob: CGFloat = 44
    static let icon: CGFloat = 20
}

enum Motion {
    /// Фирменное «проявление» split.
    static let reveal: Double = 0.9
    static let response = Animation.snappy(duration: 0.2)
}
