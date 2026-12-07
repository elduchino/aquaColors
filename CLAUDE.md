# Dive Color Corrector (репозиторий aquaColors)

iOS-приложение подводной цветокоррекции фото и видео. Swift 6 + SwiftUI, iOS 17+, только iPhone, портрет. Бэкенда и аккаунта нет.

- План, принятые решения и трактовки ТЗ: `docs/plan.md`. ТЗ: `docs/tz-v1.0.pdf`. Название: `docs/names.md`.
- Где plan.md расходится с ТЗ, действует plan.md.

## Правила

- **Коммит и пуш — только по просьбе владельца.**
- Общение с владельцем — по-русски. Язык интерфейса приложения — английский.
- Только SPM, без CocoaPods.
- `.xcodeproj` не редактируется и не коммитится: все настройки — в `project.yml`.
- Тексты интерфейса — ключами в `App/Resources/Localizable.xcstrings`, не литералами в коде.
- Имя под иконкой задаётся только в `APP_DISPLAY_NAME` (`project.yml`), в коде — `AppInfo.displayName`. Не «DiveColor».
- При использовании «required reason API» (например, `UserDefaults`) или сборе данных обновить `App/Resources/PrivacyInfo.xcprivacy`.

## Сборка и тесты

Нужны Xcode 27 и XcodeGen (`brew install xcodegen`).

Сгенерировать проект (после клона, правки `project.yml`, добавления или удаления файлов):

```bash
xcodegen generate
```

Тесты движка на Mac (быстро, без симулятора):

```bash
swift test --package-path Packages/AquaEngine
```

Тесты движка на симуляторе:

```bash
xcodebuild -project DiveColorCorrector.xcodeproj -scheme DiveColorCorrector -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build/DerivedData test
```

Сборка приложения:

```bash
xcodebuild -project DiveColorCorrector.xcodeproj -scheme DiveColorCorrector -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build/DerivedData build
```

Запуск: `build/DerivedData/Build/Products/Debug-iphonesimulator/DiveColorCorrector.app` на симуляторе.

Реальное устройство — iPhone 12 владельца (кабель, Developer Mode), Team ID `255X9YSB52`, bundle `com.alfapine.divecolorcorrector`.

## Структура

```
project.yml              описание Xcode-проекта (XcodeGen)
App/Info.plist           пишется вручную
App/Sources/             SwiftUI-приложение
App/Resources/           Localizable.xcstrings, PrivacyInfo.xcprivacy
Packages/AquaEngine/     движок без UI и его тесты
docs/                    план, ТЗ, название
```

## AquaEngine

- `Tool` — 11 инструментов; порядок кейсов = порядок в ленте (D1). Magic Wand в `Tool` не входит.
- `Params` — значения инструментов: ограничиваются диапазоном, точность 0.01.
- `Pipeline` — `CIImage` + `Params` → `CIImage`; порядок фильтров фиксирован в `Pipeline.order`. Нейтральные инструменты пропускаются. Фильтры пока заглушки (этап 1).
