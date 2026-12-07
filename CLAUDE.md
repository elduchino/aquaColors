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
Packages/AquaEngine/     движок без UI и его тесты (+ AquaEngineTestSupport: синтетика, ΔE2000)
tools/engine-bench/      macOS-утилита «папка кадров → index.html до/после»
samples/                 кадры владельца для engine-bench (в .gitignore)
docs/                    план, ТЗ, название, бриф этапа 1
```

## AquaEngine

- `Tool` — 11 инструментов; порядок кейсов = порядок в ленте (D1). Magic Wand в `Tool` не входит.
- `Params` — значения ползунков: ограничиваются диапазоном, точность 0.01. Пресеты хранят только `Params`.
- `Analysis` — модель кадра от Magic Wand (вуаль по каналам, компенсация красного/синего 3C, усиления каналов, насыщенность средних тонов, сила локального контраста + диагностика: каст, мутность, доля воды, разброс цвета). `Codable`, хранится с сессией файла. Color Correction смешивает оригинал (0) и «полную коррекцию» по `Analysis` (1).
- `Analyzer().analyze(image)` → `MagicWandResult { analysis, params }`. Анализ всегда на копии 512 px по длинной стороне, поэтому не зависит от разрешения (превью = экспорт = кадр видео).
- `Pipeline().apply(params, analysis:, to:)` — `CIImage` → `CIImage`, порядок `Pipeline.order` (раздел 8 ТЗ), нейтральные инструменты пропускаются (CC = 0 → пиксель-в-пиксель оригинал).

### Цвет: LUT, а не свои ядра

- Своих Metal/CI-ядер нет: SwiftPM не компилирует `-fcikernel`. Вся попиксельная часть (Color Correction, Exposure, Highlights, Shadows, Black Point, Contrast, Brightness, Hue, Saturation) — одна функция цвета `ColorTransform`, запечённая на CPU в 3D LUT 48³ (`ColorCube`; узлов в 3 раза больше, чем у 33³, — тот давал p99 ΔE 1.7 после итерации 2) и применённая `CIColorCubeWithColorSpace`. LUT кэшируется (последние 8).
- Перед LUT при Color Correction стоит шейпер `CIColorMatrix` (вуаль и усиления по каналам), иначе красный с усилением ×5–10 сжат в пару ячеек LUT и «ступенит».
- **Пространство — Display P3** (линейный для математики, с кривой sRGB для узлов LUT). Кадры iPhone/GoPro помечены P3; бирюза воды вне sRGB, и в sRGB красный канал у неё отрицательный — при обрезке информация терялась бы.
- Пространственное — встроенные фильтры, радиусы в долях длинной стороны: локальный контраст (часть CC) `CIUnsharpMask` 2 % с маской «не блики», Sharpness `CISharpenLuminance` 0.06 %, Vignette `CIVignetteEffect` 75 % полудиагонали.
- Black Point: значение v → уровень черного 0.05·v в линейном P3 (`ColorTransform.blackPointScale`).
- Если LUT и встроенных фильтров станет мало (маски, локальные операции) — свои ядра отдельным решением в `docs/plan.md`.

### Порядок шагов Magic Wand (`Analyzer`, `ColorTransform.correct`)

1. Статистика на 512 px (линейный P3): средние, перцентили, доля «воды», разброс хроматичностей, мутность.
2. Вуаль: из каждого канала вычитается перцентиль 0.5 % (не больше 80 % среднего).
3. Компенсация красного (и синего в зелёной воде) по 3C Ancuti — **до** баланса белого — ровно настолько, чтобы усиление канала было не больше 2.5× зелёного.
4. Баланс белого: среднее геометрическое gray-world и white-patch, вода весит меньше; предел отношения усилений 5× (3× при «мало цветовой информации»); при «мало цветовой информации» сохраняется до 30 % каста. Цель — не серый, а чуть тёплый: множители (1.05, 1, 0.96), в кадрах почти без красного (R/G среднего < 0.05…0.25) ещё теплее, до (1.11, 1, 0.94).
5. Растяжка: 99.5 % максимума каналов → 0.92, мягкое плечо выше 0.8.
6. Ограничители: вода сверху кадра (плавная, сине-зелёная) после коррекции R ≤ 0.8·G; сиреневых пикселей (оттенок 220–300°) ≤ 20 % кадра; блики в светлых местах оригинала не теплее белого.
7. Dehaze: локальный контраст 0.22 + 0.8·мутность (≤ 0.45) и вибранс средних тонов 0.2 + 0.2·мутность + 0.15·«мало информации» (сильнее для ненасыщенных, `× (1 − sat)`). Локальный контраст не зависит от Color Correction (полный с CC ≥ 0.5): тон отделён от силы цвета.
8. Защита кожи и песка: насыщенность светлых тёплых тонов (оттенок ≈ 25°) выше 0.5 сжимается вдвое; то же в Saturation > 1.50.
9. Рекомендации: Color Correction 0.5–1 по касту, −0.3 при «мало цветовой информации» (вода ≥ 70 % или разброс < 0.09); Black Point по остаточной вуали; Sharpness 0.30–0.40 по мутности (верх диапазона ТЗ); Shadows 0–0.3, если медиана яркости после коррекции ниже 0.42.

## engine-bench

Папка кадров (JPEG, HEIC, PNG, TIFF, DNG и другие RAW через `CIRAWFilter`; видео пропускаются) → `index.html` с парами «до | после», значениями `Params` и `Analysis`, временем анализа и рендера; оценки «естественно / плохо» сохраняются в браузере.

```bash
swift run -c release --package-path tools/engine-bench engine-bench samples -o build/bench
open build/bench/index.html
```

Флаги: `--strength 0.8` (Color Correction), `--long-side 2048` (размер рендера), `--set saturation=1.2` (любой инструмент по `Tool.rawValue`, можно несколько), `--compare build/bench-v1` (третья колонка: «до | прошлый прогон | после» — копирует «после» из `index.html` прошлой папки), `--make-synthetic <папка>` (синтетические «подводные» кадры: ColorChecker и «дно» × 3 типа воды + 12 МП).
