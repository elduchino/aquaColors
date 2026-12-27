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

Тесты движка и приложения на симуляторе (схема включает `DiveColorCorrectorTests` — Swift Testing, модели галереи, редактора, панели видео, авто-1080p, кэша анализа, пресетов, экспорта, пачки, StoreKit (`SKTestSession`), первого запуска и настроек — и `DiveColorCorrectorUITests` — 4 сценария XCUITest этапов 3–4 + замер памяти по флагу, 3 сценария этапа 5 (`Stage5UITests`: экспорт фото, пачка из 3 фото, пресеты) и 3 сценария этапа 6 (`Stage6UITests`: первый запуск S02 → S04 → галерея, меню → пример → S18 и S16, экспорт видео у Free → S17 → покупка → S13); UI-тестам нужны доступ к фото, хотя бы 3 фото и одно видео в медиатеке (`tools/sim-videos.swift`): `xcrun simctl privacy booted grant photos com.alfapine.divecolorcorrector`):

```bash
xcodebuild -project DiveColorCorrector.xcodeproj -scheme DiveColorCorrector -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build/DerivedData test
```

**Порядок прогонов (решение владельца 2026-12-10)** — сборка и тесты на M1 Air медленные:
- в середине этапа — только нужные тесты: `-only-testing:<Таргет>[/<Набор>]` и `-collect-test-diagnostics never` (иначе после тестов xcodebuild до ~10 мин собирает `simctl diagnose`);
- полный `xcodebuild … test` — один раз, в конце этапа;
- проверка после агента — `swift test` движка и юнит-тесты приложения (`-only-testing:DiveColorCorrectorTests -collect-test-diagnostics never`), UI-тесты агент уже прогнал в конце этапа;
- механические части (тексты, мелкие правки, документы) — агенту на Sonnet, сложные — на Opus.

Сборка приложения:

```bash
xcodebuild -project DiveColorCorrector.xcodeproj -scheme DiveColorCorrector -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build/DerivedData build
```

Запуск: `build/DerivedData/Build/Products/Debug-iphonesimulator/DiveColorCorrector.app` на симуляторе.

Медиатека симулятора (после запуска симулятора): `xcrun simctl addmedia booted samples/*.JPG samples/GX010002.MP4`; ~1000 синтетических кадров для замера галереи: `swift tools/sim-library.swift build/sim-library 1000 && xcrun simctl addmedia booted build/sim-library/*.jpg`; короткие синтетические ролики 1080p со звуком (UI-тест S09, замер памяти; дата съёмки — сейчас, поэтому они сверху галереи): `swift tools/sim-videos.swift build/sim-videos 10 && xcrun simctl addmedia booted build/sim-videos/*.mp4`. Сброс доступа к фото (снова покажет S03): `xcrun simctl privacy booted reset photos com.alfapine.divecolorcorrector`. Скриншот: `xcrun simctl io booted screenshot build/shot.png`.

Замеры: запуск с `SIMCTL_CHILD_AQUA_TIMING=1 xcrun simctl launch …` печатает отметки `[timing]`; холодный старт, Magic Wand, анализ видео, решение авто-1080p и память (`footprint` при открытии и закрытии редактора видео) пишутся и в журнал: `xcrun simctl spawn booted log show --last 10m --info --predicate 'subsystem == "com.alfapine.divecolorcorrector"'`, ползунок → кадр — уровень debug (`log stream --level debug`). Память при открытии и закрытии 10 роликов: `TEST_RUNNER_AQUA_MEMORY_TEST=1 xcodebuild … test -only-testing:DiveColorCorrectorUITests/SmokeUITests/testVideoOpenCloseMemory`, затем строки `footprint` из журнала.

Корень — `RootView` по `LaunchFlow.step`: онбординг S02 (один раз) → S03, пока доступ `notDetermined` → мягкий paywall S04 (один раз, не у Pro) → галерея S06 в `NavigationStack`; фото открывает редактор S08, видео — редактор S09; «Correct N items» — пачка S12.

Pro для отладки (только Debug-сборка): `xcrun simctl launch booted com.alfapine.divecolorcorrector -AQUA_PRO 1` (или `SIMCTL_CHILD_AQUA_PRO=1`), по умолчанию Free. Свои пресеты (Debug): `-AQUA_RESET_PRESETS 1` — удалить при запуске (все UI-тесты передают его вместе с `-AQUA_RESET_SETTINGS 1`, иначе остатки упавшего прогона занимают лимит Free). Первый запуск (Debug): `-AQUA_RESET_ONBOARDING 1` — снова S02 и S04, `-AQUA_SKIP_ONBOARDING 1` — без них (UI-тесты этапов 3–5 запускаются с ним); `-AQUA_RESET_SETTINGS 1` — настройки S16 по умолчанию (все UI-тесты: иначе Edit Existing, оставленный ручной проверкой, ломает сценарии экспорта). StoreKit: запуск из Xcode берёт `App/StoreKit/Products.storekit` из схемы (Run); через `simctl launch` конфигурации нет и приложение идёт в настоящий App Store (на симуляторе возможен системный вход в Apple Account — **данные не вводить, Cancel**). Поэтому при запуске через `simctl` и в UI-тестах — подделка магазина (только Debug) `-AQUA_FAKE_STORE <режим>`: `1` — покупка проходит, `cancel`, `pending`, `fail`, `noprice` (Retry); цена подделки — «$0.00 (fake store)». Журнал пачки и экспорта — категории `batch` и `export` (footprint после каждого файла, время экспорта фото и видео).

Реальное устройство — iPhone 12 владельца (кабель, Developer Mode), Team ID `255X9YSB52`, bundle `com.alfapine.divecolorcorrector`.

## Структура

```
project.yml              описание Xcode-проекта (XcodeGen)
App/Info.plist           пишется вручную
App/Sources/             SwiftUI-приложение: RootView, DesignSystem/ (токены и компоненты, этап 6.5), Shared/ (AppInfo, AppHeader и заглушки, LaunchMetrics — старт и память),
                         Features/Permissions (S03, PhotoAccess), Features/Gallery (S06),
                         Features/Editor (общий каркас S08/S09 + S10, EditorModel, сессии, редактор фото),
                         Features/VideoEditor (S09: контроллер, панель видео, холст, DirectPreview, кэш анализа, авто-1080p),
                         Features/Presets (S11), Features/Export (S13/S14, ошибки, сохранение), Features/Batch (S12),
                         Shared/ProAccess (Free / Pro), Shared/SplitThumbnail, Features/Purchase (StoreKit, S17/S04),
                         Features/Onboarding (S02, LaunchFlow), Features/Examples, Features/Menu (S15), Features/Settings (S16),
                         Features/Help (S18)
App/StoreKit/Products.storekit  локальная конфигурация StoreKit (Run в схеме, SKTestSession в юнит-тестах)
App/Resources/Examples/  пример фото и видео (кадры владельца)
App/Tests/Unit, App/Tests/UI  тесты приложения (Swift Testing, XCUITest)
App/Resources/           Localizable.xcstrings, PrivacyInfo.xcprivacy, Fonts/ (Barlow, OFL.txt)
Packages/AquaEngine/     движок без UI и его тесты (+ AquaEngineTestSupport: синтетика, ΔE2000; AquaVideo: видео)
tools/engine-bench/      macOS-утилита «папка кадров → index.html до/после»
tools/video-bench/       macOS-утилита «папка роликов → index.html + экспортированные MP4»
tools/sim-library.swift  синтетические JPEG для медиатеки симулятора
tools/app_icon/concepts.swift  иконка (вариант C2: рыба на split «до / после» в видоискателе); `swiftc -O tools/app_icon/concepts.swift -o build/icongen && build/icongen --final build/icons/final`, затем скопировать PNG в App/Resources/Assets.xcassets/AppIcon.appiconset (светлая, тёмная, тонированная)
tools/sim-videos.swift   синтетические ролики 1080p со звуком для медиатеки симулятора
samples/                 кадры и ролики владельца (в .gitignore)
docs/                    план, ТЗ, название, брифы этапов 1–6.5, docs/design/plan.md — дизайн-план
```

## Приложение (этапы 3–4)

- **Галерея** (`GalleryModel`): `PHFetchResult` по индексу (новые сверху), `PHCachingImageManager` с окном ±60 ячеек, обновление через `PHPhotoLibraryChangeObserver` (обработчик `nonisolated`, на главный поток — `Task { @MainActor }`). Выбор до 30 (`GallerySelection`), плотность 3 → 4 → 2 в `UserDefaults` (`gallery.gridColumns`). `PHPhotoLibraryPreventAutomaticLimitedAccessAlert` в `Info.plist`.
- **Редактор**: `EditorModel` — чистая логика (D9–D12, сессии, сравнение), тестируется без UI; `PhotoEditorController` — загрузка (`PhotoLoader`: JPEG/HEIC, RAW-only через `CIRAWFilter`, пара RAW+JPEG → JPEG), Magic Wand на полном кадре, рендер; `PhotoRenderer` — превью-растр RGBAh под экран (детальная копия до 4096 px при увеличении), кадры на фоновой очереди, промежуточные запросы ползунка отбрасываются; `PhotoCanvas` — `MTKView` (рисует по запросу) с общим `VideoCompositionFactory.context`, Display P3, split в пикселях drawable.
- **Сессии** — SwiftData `EditSessionRecord` по `PHAsset.localIdentifier`: `EditState` в JSON (`Params`, `autoParams`, `Analysis`, Magic Wand вкл/выкл). Кадры и имена файлов не хранятся. Автосохранение при уходе в фон.
- Трактовки ТЗ D9–D16 (сброс двойным тапом, Magic Wand вкл/выкл, Revert, Save/Discard, пачка, Save New, пресеты) — `docs/plan.md`, раздел 5.
- **Общий каркас S08 / S09** — `EditorScaffold` (`Features/Editor/EditorScaffold.swift`): шапка, кадр с наложениями (загрузка / анализ с процентами и Cancel / ошибка / метка «Original»), панель источника, лента, ползунок с Presets, значением и split, режим «Оригинал» с Revert, подтверждения D10–D12 и Continue / Start over, автосохранение и пауза при уходе в фон. Отличаются контроллер (протокол `EditorController`: `editChanged`, `compareChanged`, `continueSession`, `startOver`, `stop`, `sceneDidDeactivate`, проценты загрузки и анализа), холст и панель. Фото: `PhotoEditorController` + `PhotoCanvas`, панели нет; видео: `VideoEditorController` + `VideoCanvas` + `VideoPanel`. `EditorModel` один на оба.
- **Редактор видео S09** (`Features/VideoEditor`): `VideoAssetLoader` (PhotoKit, iCloud с процентами, отмена задачи отменяет запрос) → плеер с оригиналом сразу (анализ идёт с процентами поверх кадра, лента скрыта до конца) → `VideoAnalyzer` → Magic Wand применяется сам, плеер не пересоздаётся. Magic Wand видео = `VideoTimeline`; в `EditState` видео — `Params` ролика, `autoParams` = `timeline.params`, `analysis` не используется, `timelineKey` — ссылка на кэш. Ползунки → `VideoRenderState.params` поверх таймлайна, на паузе — повторный точный seek (композиция) или перерисовка последнего кадра (`DirectPreview`). Сравнение: `model.compare` / `isHolding` → `state.mode` / `isHoldingOriginal`.
- **Панель видео** — `VideoTransport` (без AVFoundation, протокол `PlayerControl`, тестируется с заглушкой): Play / Pause, время слева, справа длительность или остаток (тап), перемотка с паузой и возвратом прежнего состояния, конец ролика → начало и пауза, VoiceOver: «0:05 of 0:13», adjustable ±5 с. Mute — в углу кадра, на сессию редактора; `AVAudioSession` `.playback`.
- **Кэш анализа** — `TimelineCache`: `Application Support/Timelines/<sha256(localIdentifier)>.json` (`VideoTimeline: Codable` + дата изменения ассета, другая дата — промах), не в резервной копии; предел 50 роликов / 200 МБ, вытесняются давно не использованные (время изменения файла, отсюда `NSPrivacyAccessedAPICategoryFileTimestamp` в `PrivacyInfo`). Повторное открытие (и после Discard) — без анализа; Continue без кэша — анализ, правки сессии сохраняются; Start over — анализ заново.
- **Превью видео**: устройство — композиция в `AVPlayer`, симулятор — `DirectPreview` (`AQUA_PREVIEW=composition|output`), рендер общим `VideoCompositionFactory.context`. **Авто-1080p** (`PreviewQualityMonitor`, только у роликов с короткой стороной > 1080): старт в полном размере; первые 2 с воспроизведения после анализа (без 0.5 с прогрева): пропущено > 10 % кадров или p90 времени кадра > длительности кадра → `.preview(maxShortSide: 1080)` до конца сессии и метка «1080p preview». Счёт кадров — `VideoRenderState.takeFrameStats()` (композиция) или `DirectPreview.takeFrameStats()`. Зум видео — трансформация слоя (без детальной копии).
- Заглушки `StubSheet` и `PaywallStubSheet` сняты на этапе 6.

## Приложение (этап 5)

- **`ProAccess`** (`Shared/ProAccess.swift`) — единственная точка Free / Pro (D2): знак на экспорте, экспорт видео, лимит 3 своих пресетов, видео в пачке. С этапа 6 — StoreKit (`PurchaseStore`) и paywall S17; Debug-переключатель `-AQUA_PRO 1`.
- **Пресеты S11** (`Features/Presets`: `PresetLibrary`, SwiftData `PresetRecord`): Original + 3 стартовых (`StarterPresets`, значения и обоснование — `docs/plan.md` 4.6) + свои (имя 1–40, Rename / Duplicate / Delete; у стартовых только Duplicate). Пресет хранит только `Params` и применяется поверх анализа файла; применение — правка (D12), сброс D9 — к значениям пресета, выбранный пресет хранится в сессии (D16).
- **Экспорт S13/S14** (`Features/Export`): `ExportCoordinator` — общий для фото и видео. `PhotoExporter` — полный кадр тем же `Pipeline`, общий `CIContext`, Display P3; JPEG / HEIF / PNG и качество. Метаданные исходника (EXIF, GPS, TIFF, IPTC) копируются, ориентация → 1, словари производителя (`MakerApple` и т. п.) выбрасываются, `Software` = `AppInfo.displayName`. Знак Free — `AquaEngine.Watermark` (и на превью S13, и в файле). Оценка размера фото — кодирование копии 2048 px с пересчётом на полный размер. Видео — `VideoExporter.maxShortSide` (Original / 1080p / 720p, выше исходного нельзя, битрейт пропорционально пикселям), полноэкранный прогресс с отменой. Сохранение — `MediaSaver`: только новая копия (D15) через `PHAssetCreationRequest`, дата и геометка исходника. Share — рендер в `tmp/Export/`, папка чистится после листа и при запуске. Ошибки (`ExportFailure`: нет места, нет доступа, исходник недоступен, прочее) — экран с причиной, Retry и Open Settings; правки не теряются. Проверка места — `volumeAvailableCapacityForImportantUsage` (`NSPrivacyAccessedAPICategoryDiskSpace`, E174.1).
- **Пачка S12** (D14, `Features/Batch`): `BatchCenter` (`@Observable`, одна очередь на приложение) + `BatchJob` в SwiftData (`BatchJobRecord`). Фаза 1 — анализ каждого файла (Magic Wand или пресет поверх анализа) в сессию файла, без рендера; фаза 2 после S13 — рендер и сохранение. Статусы: Waiting, Processing, Done, Failed (причина), Cancelled, Not processed. Cancel отменяет не начатые, готовые остаются; битый файл пропускается и попадает в сводку S14. Работа над файлом — протокол `BatchWorker` (`PhotoKitBatchWorker`; в тестах подделка, хранилище `InMemoryBatchStore`).
- **Фон пачки:** Core Image рендерит на GPU, а GPU в фоне недоступен (`BGContinuedProcessingTask` с GPU требует отдельного entitlement). Поэтому при уходе в фон текущий файл прерывается и возвращается в очередь, `beginBackgroundTask` — только на запись статусов; при возвращении очередь продолжается сама. После принудительного закрытия незавершённые файлы — «not processed», в галерее алерт Resume / Discard.
- SwiftUI: состояние, которое лист читает после асинхронной загрузки (миниатюра S14), держать в наблюдаемой модели, а не в `@State` экрана — лист не видел обновление `@State` из задачи.

## Приложение (этап 6)

- **StoreKit 2** (`Features/Purchase/PurchaseStore.swift`): один non-consumable `com.alfapine.divecolorcorrector.pro.lifetime`, цена — только `Product.displayPrice`. При запуске — `Transaction.currentEntitlements`, всё время — слушатель `Transaction.updates` (создаётся в `nonisolated static`-фабрике, на главный поток — `Task { @MainActor }`): покупка, Ask to Buy, возврат денег и отзыв меняют `ProAccess.isEntitled` без перезапуска. Restore — `AppStore.sync()`. Магазин за протоколом `StoreBackend`: `AppStoreBackend` (StoreKit 2; в Release — всегда) и `FakeStoreBackend` (только Debug: по `-AQUA_FAKE_STORE` и всегда в хосте юнит-тестов, чтобы приложение-хост не ходило в настоящий App Store).
- **Тесты покупок (D20):** юнит-тесты `PurchaseStoreTests` — настоящий StoreKit через `SKTestSession(configurationFileNamed: "Products")` (файл в ресурсах `DiveColorCorrectorTests`), `AppStore.sync()` подменён (`AppStoreBackend(syncAction: {})`) — настоящий даже в тестовой сессии может показать вход в Apple Account и повесить прогон; набор с `.timeLimit(.minutes(1))`. UI-тесты запускают приложение с `-AQUA_FAKE_STORE 1` (XcodeGen не умеет StoreKit-конфигурацию в Test-действии схемы, а `SKTestSession` из процесса UI-теста на приложение не действует), `executionTimeAllowance = 300` — действует с `-test-timeouts-enabled YES`.
- SwiftUI: `accessibilityIdentifier` на контейнере перекрывает идентификаторы дочерних кнопок (так терялись `onboarding.continue` и `paywall.close`) — ставить только на листья; карточка тарифа — один элемент (`children: .combine`), цена — в его подписи.
- **Гейт с возвратом к действию:** `ProAccess.gate(action) { … }` — разрешено: действие сразу; иначе — `PaywallRequest`, действие ждёт. Лист `.paywallSheet($request)` при закрытии вызывает `paywallClosed`: действие выполняется ровно один раз, если стало разрешено (экспорт видео → опции S13, пачка → S12, пресет → Add, Remove watermark → S13 без знака).
- **Paywall S17 / S04** (`PaywallView`): крестик слева, split-картинка примера, причина, 4 преимущества, карточка Lifetime с ценой (или Retry), Continue, Restore, Terms / Privacy; «You are Pro» → Continue. Отмена — без сообщений, pending — «waiting for approval», ошибка — текст и Retry.
- **Первый запуск** (`LaunchFlow`, флаги `launch.onboardingCompleted`, `launch.softPaywallShown` в `UserDefaults`): S01 — `UILaunchScreen` в `Info.plist` (цвет `LaunchBackground`, логотип `LaunchLogo`, генератор — `tools/app_icon/concepts.swift --launch`); S02 — 3 слайда, тексты из ТЗ, Skip; картинки слайдов и paywall — `ExampleArt` (тот же движок на примере); готовятся в фоне через 1.5 с после старта и кэшируются в `Library/Caches/ExampleArt/` (`ExampleArtCache`, ключ — версия, сборка, размер; в Debug ещё дата исполняемого файла). Повтор онбординга — S18 «Show onboarding again».
- **Примеры** (`ExampleMedia`): `App/Resources/Examples/ExamplePhoto.jpg` и `ExampleVideo.mp4`, псевдо-id `example:photo` / `example:video` идут через обычные редакторы (сессия в памяти, плашка «Example — …», экспорт как у своих файлов, Edit Existing недоступен). Вход — меню S15 и пустые состояния галереи.
- **Меню S15** (`SideMenu`, «?» в галерее): примеры, Support (S18), Privacy, Terms, Get Pro / Pro active. «?» в редакторе — сразу S18 (D18).
- **Настройки S16** (`AppSettings` — `@Observable` поверх `UserDefaults`, ключи `settings.*`): тема, RAW/JPEG для пары, Save New / Edit Existing, формат и качество фото, разрешение и качество видео (Medium = битрейт ×0.6, `VideoExporter.bitrateFactor`), знак у Pro (Off / имя приложения), Restore, версия, Privacy, Terms, Support. Значения — умолчания S13 и пачки.
- **Помощь S18** (`HelpView`): 5 вопросов-аккордеонов, Contact Support (`MFMailComposeViewController` или `mailto:`; версия, модель, iOS — без фото), Show onboarding again. Адрес `AppInfo.supportEmail` — `support@alfapine.com` (подтверждён владельцем).
- **Edit Existing (D19)**: только фото из медиатеки, после подтверждения; `PHContentEditingInput` → JPEG → `PHContentEditingOutput` + `PHAdjustmentData` (`EditAdjustment`: формат приложения, `Params` в JSON) — обратимо в «Фото» → Revert. Видео, пачка и примеры — всегда новая копия. Замыкания PhotoKit — `nonisolated`.
- **Лимиты видео** (`VideoLimits`): > 10 мин или > 4K — сообщение при открытии (`VideoLimitError`) и пропуск с причиной в пачке (`ExportFailure.videoLimit`). HDR — пометка в S13 «HDR video will be converted to SDR (Rec.709)».

## Дизайн-система (этап 6.5)

План, палитра, контраст и решения владельца — `docs/design/plan.md`. **Экраны берут цвета, шрифты, отступы и стили кнопок только из `App/Sources/DesignSystem/`**, без своих чисел и цветов.

- `Palette` — базовая палитра (Deep `#0B2433`, Murk `#5F9C8E` «до», Clownfish `#F05A19` «после» и действие, Sunlit — предупреждение, Slate, Mask) и роли: оболочка следует теме (`background`, `surface`, `raised`, `ink`, `ink2`, `warning`; светлая / тёмная через `UIColor` с провайдером), `Palette.Editor` — всегда тёмный нейтральный редактор (чёрный под кадром, графит). Спектр глубины — только дорожка Color Correction, кольцо Magic Wand, прогресс анализа. Оранжевым текстом не пишем (3.4 : 1 на белом): только заливка с подписью Deep и знаки выбора. Системный акцент (`AccentColor`) — Deep / белый, не синий.
- `Typography` — SF Pro для слов; Barlow SemiBold (заголовки, название, цена) и Barlow Semi Condensed (значения ползунка, таймкоды, размеры; табличные цифры) — `Font.custom(_:size:relativeTo:)`, файлы и `OFL.txt` в `App/Resources/Fonts/`, `UIAppFonts` в `Info.plist`.
- `Spacing`, `Radius` (по иерархии: кадр 0, метка 6, миниатюра 12, группа 20, кнопки — капсула), `Line`, `Size` (касание 44, кнопка 54, кружок инструмента 48), `Motion`.
- Компоненты: `.primary` / `.secondary` / `.text` стили кнопок, `ToolGlyph` (12 своих глифов инструментов, `Canvas` цветом `foregroundStyle`), `ValueSlider` (вид ползунка редактора; касания, VoiceOver и UI-тесты — прозрачный `UISlider` поверх, `ClearSlider` в `EditorScaffold`, идентификатор `editor.slider`: XCUITest не двигает `accessibilityRepresentation`), `SplitKnob` (ручка «◀ ▶», есть `UIImage` для UIKit-холстов), `SplitPicture` (картинка «до / после» с движением линии — S02, S04 / S17), `FrameTag` / `FrameTagView` (метки на кадре), `SelectionMark`, `CheckMark`, `ProgressBar`, `EmptyStateView`, `OverlayIconLabel`, `.shellList()` / `.shellRow()` / `GroupHeader` / `.shellSheet()` для списков и листов оболочки, `BarBackground` (материал; Reduce Transparency — сплошной цвет).
- **Фирменное движение** — «проявление» split: на первом открытии файла (результат Magic Wand, `EditorModel.magicWandFinished`) кадр — оригинал, линия за 0.9 с идёт справа налево (`EditorModel.reveal`, `displayCompare`; ведёт `EditorScaffold.runReveal`). Не при Continue и Revert; касание сравнения или удержание прерывает; Reduce Motion — без движения. Видео — тот же путь через `VideoRenderState.mode` (линия 10–90 %, как ограничивает движок). Debug: `-AQUA_NO_REVEAL 1` выключает (все UI-тесты запускаются с ним).
- Миниатюры пресетов S11 — `EditorController.presetPreviews` (текущий кадр, 144 px, тот же `Pipeline` / `FrameRenderer`, в фоне).
- Знак Free: `Watermark.fontFraction` 0.036 (было 0.045).
- Скриншоты «до / после»: `DesignShotsUITests` (пропускается без `TEST_RUNNER_AQUA_SHOTS_DIR`), обёртка `build/design/shoot.sh <before|after> <light|dark> [accessibility3] [тест]`, результаты — `build/design/shots/`.

## AquaEngine

- `Tool` — 11 инструментов; порядок кейсов = порядок в ленте (D1). Magic Wand в `Tool` не входит.
- `Params` — значения ползунков: ограничиваются диапазоном, точность 0.01. Пресеты хранят только `Params`. `Codable` — словарь `Tool.rawValue → значение` (неизвестные ключи пропускаются), хранится в сессии файла.
- `Analysis` — модель кадра от Magic Wand (вуаль по каналам, компенсация красного/синего 3C, усиления каналов, насыщенность средних тонов, сила локального контраста + диагностика: каст, мутность, доля воды, разброс цвета). `Codable`, хранится с сессией файла. Color Correction смешивает оригинал (0) и «полную коррекцию» по `Analysis` (1).
- `Analyzer().analyze(image)` → `MagicWandResult { analysis, params }`. Анализ всегда на копии 512 px по длинной стороне, поэтому не зависит от разрешения (превью = экспорт = кадр видео).
- `Pipeline().apply(params, analysis:, to:)` — `CIImage` → `CIImage`, порядок `Pipeline.order` (раздел 8 ТЗ), нейтральные инструменты пропускаются (CC = 0 → пиксель-в-пиксель оригинал).

### Цвет: LUT, а не свои ядра

- Своих Metal/CI-ядер нет: SwiftPM не компилирует `-fcikernel`. Вся попиксельная часть (Color Correction, Exposure, Highlights, Shadows, Black Point, Contrast, Brightness, Hue, Saturation) — одна функция цвета `ColorTransform`, запечённая на CPU в 3D LUT 48³ (`ColorCube`; узлов в 3 раза больше, чем у 33³, — тот давал p99 ΔE 1.7 после итерации 2) и применённая `CIColorCubeWithColorSpace`. LUT кэшируется (последние 8).
- Перед LUT при Color Correction стоит шейпер `CIColorMatrix` (вуаль и усиления по каналам), иначе красный с усилением ×5–10 сжат в пару ячеек LUT и «ступенит».
- **Пространство — Display P3** (линейный для математики, с кривой sRGB для узлов LUT). Кадры iPhone/GoPro помечены P3; бирюза воды вне sRGB, и в sRGB красный канал у неё отрицательный — при обрезке информация терялась бы.
- Пространственное — встроенные фильтры, радиусы в долях длинной стороны: локальный контраст (часть CC) — нерезкая маска 2 % с маской «не блики» (с этапа 2 размытие считается на копии, уменьшенной до 4×: `Pipeline.unsharpMask`, совпадает с `CIUnsharpMask` до 0.02/255 в среднем, на 4K-видео в разы быстрее), Sharpness `CISharpenLuminance` 0.06 %, Vignette `CIVignetteEffect` 75 % полудиагонали.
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

## AquaVideo

Таргет в пакете `AquaEngine` (iOS 17, macOS 14), зависит от `AquaEngine`; AVFoundation есть только здесь.

- **Один путь кадра для превью, экспорта и анализа — `FrameProcessor`** (`FrameRenderer` → тот же `Pipeline`). Превью в плеере — `VideoCompositionFactory.make(asset:state:purpose:)` → `AVVideoComposition` с CI-обработчиком, который вызывает `FrameProcessor`. **Анализ, экспорт и метрика мерцания композицию не используют**: `AVAssetReaderTrackOutput` (4:2:0 как у декодера, HDR — 10 бит, `decoderSettings(hdr:)`) → `FrameProcessor` → рендер общим `VideoCompositionFactory.context`. Причина: каждый экземпляр композиции с CI-обработчиком оставляет в AVFoundation/Metal 6–13 МБ, которые не освобождаются (даже с общим `CIContext`; проверено пробой), — 12–40 МБ на каждый анализ/экспорт; после перехода рост 0.17 МБ на проход (`video-bench --leak-check 10`). Все рендеры — одним `CIContext` на процесс: новый контекст заново компилирует Metal-ядра. Цели: `.preview(maxShortSide:)` (`nil` — полный размер, `1080` — превью 1080p, обработка на уменьшенном кадре), `.export` (полный размер, естественная ориентация трека, поворот — `transform` дорожки записи, как у исходника), `.analysis(maxLongSide: 512)` (оригинал без обработки).
- **`FrameProcessor`** — единственный путь кадра (HDR → SDR, поворот, масштаб, `FrameRenderer`, split); принимает кадр и в экранной ориентации (композиция), и в естественной (кадры трека, `AVPlayerItemVideoOutput`).
- **Симулятор iOS 27**: `AVPlayer` не проигрывает композицию с собственной обработкой кадра (CI-обработчик или свой `AVVideoCompositing`): ошибка -12784, элемент `.failed`, чёрный экран; на Mac та же композиция играет, `AVAssetReader` с композицией (анализ, экспорт) на симуляторе работает. Поэтому редактор S09 на симуляторе показывает превью через `DirectPreview` (`App/Sources/Features/VideoEditor/`) (`AVPlayerItemVideoOutput` + `CADisplayLink` → `FrameProcessor` → `CALayer`), на устройстве — через композицию; переключатель `AQUA_PREVIEW=composition|output`. HDR в `DirectPreview` на симуляторе пересвечен (кадр без запаса яркости) — только отладка.
- **Swift 6 и колбэки**: замыкания для Photos (`performChanges`), KVO, прогресса анализа и экспорта создаются в `nonisolated static`-фабриках или помечены `@Sendable` и на главный поток переходят через `Task { @MainActor in }` — иначе замыкание наследует `@MainActor` и падает на чужой очереди (`dispatch_assert_queue_fail`).
- **Поворот.** На текущих SDK обработчик получает кадр уже с `preferredTransform` (проверено на GoPro 90°); если кадр пришёл в естественном размере у повёрнутого трека, поворот применяется сам (`Geometry.orientationTransform`, тест сверяет с AVFoundation). Split считается в экранных координатах.
- **Состояние** — `VideoRenderState` (lock): `params`, `timeline`, `mode` (`.result` / `.split(x)` / `.original`, линия 10–90 %), `isHoldingOriginal`. Обработчик читает снимок на каждом кадре — плеер не пересоздаётся. На паузе после смены состояния (путь через композицию) нужен повторный seek на текущее время с нулевым допуском (иначе кадр не перерисуется).
- **`VideoAnalyzer`** → `VideoTimeline`: один проход `AVAssetReader` (кадры 512 px), отпечаток каждого кадра (гистограммы 3×16) → `SceneCutDetector` (скачок расстояния > 0.25 и > 4× медианы последних 15 кадров, сцена ≥ 0.5 с); `Analyzer` на ключевых кадрах (3 в секунду + первый кадр каждой сцены), параллельно чтению. Внутри сцены (`TimelineBuilder`): медиана 5 ключевых кадров → двусторонний гауссов фильтр (σ 1.5 с по времени × σ 0.2 по отпечатку) с локальной линейной регрессией (не запаздывает на плавной смене света, не тянет края сцены к середине); усиления — в логарифме. На смене сцены интерполяции нет. `Params` (CC, Black Point, Sharpness, Shadows) — медиана по ключевым кадрам, одни на ролик. Прогресс — колбэк, отмена — отменой задачи: проверка между кадрами, `cancelReading()` — только после выхода из цикла чтения (не из обработчика отмены: гонка с `copyNextSampleBuffer()`). `VideoTimeline` — `Codable` (кэш анализа в приложении).
- **LUT на кадр — `keyframeBlend` (решение по замерам, `video-bench --compare-strategies`, M1)**: `Pipeline.apply(params, blending: a, b, weight:, to:)` — LUT Color Correction строятся только для двух соседних ключевых кадров (они в кэше), результаты смешиваются `CIDissolveTransition`, сила локального контраста интерполируется. Построение кадра 2.2–2.7 мс против 7.0–7.4 мс у `perFrame` (LUT 48³ на каждом кадре), мерцание то же (добавлено коррекцией p99 0.0033 / 0.0081 у обоих). `quantized` (модель по шагам 0.5 с, LUT из кэша) — дешевле (1.6–2.0 мс), но ступеньки: добавленное мерцание макс 0.027–0.039 — отвергнут.
- **`VideoExporter`**: `AVAssetReaderTrackOutput` → `FrameProcessor` (режим «результат») → BGRA Rec.709 из пула `AVAssetWriterInputPixelBufferAdaptor` → `AVAssetWriter`; кодек как у исходника (HEVC → HEVC, иначе H.264), битрейт = исходному (`estimatedDataRate`), Rec.709; размер и `transform` как у исходника; все аудиодорожки passthrough (`outputSettings: nil`, у iPhone и вторая — APAC); метаданные: дата съёмки (или `creationDate` файла), геометка, производитель, модель, ПО; таймкод-трек GoPro не переносится. Запись в скрытый `.partial` рядом с результатом, перенос на место после `finishWriting`; отмена и ошибка удаляют временный файл. **Отмена — только флаг**: `reader.cancelReading()` / `writer.cancelWriting()` вызываются, когда очереди дорожек уже вышли из перекачки (`ExportJob.stop()`); вызов `cancelReading()` во время `copyNextSampleBuffer()` на другой очереди — гонка в AVFoundation (двойное освобождение буфера, SIGTRAP, ловилось тестом отмены при параллельных тестах). Прогресс по времени записанных кадров, не больше 0.99 до закрытия файла. Каждый кадр — в своём `autoreleasepool` (иначе память росла с длиной ролика).
- **HDR (HLG/PQ, iPhone)**: если композиции объявить Rec.709, AVFoundation сам переводит HDR в SDR, но по-разному: `AVAssetReader` обрезает (красный подводной сцены пропадает), генератор кадров и плеер — тонально. Поэтому у HDR-источника свойства цвета композиции не задаются, обработчик везде получает один HDR-кадр и сам переводит его в SDR (`CIToneMapHeadroom`, iOS 18+/macOS 15+; на iOS 17 — перевод AVFoundation) и в охват Rec.709; выход композиции помечен как источник. Анализ и экспорт читают HDR-трек в 10 бит 4:2:0 с пометкой HLG/PQ, `FrameProcessor` переводит в SDR, экспорт рендерит сразу в BGRA Rec.709 (`FrameWriter`). На iOS 17 без `CIToneMapHeadroom` блики HDR в анализе и экспорте обрезаются.
- **Ловушка SwiftPM**: бинарник помечается SDK, равным минимальной версии платформы пакета (`sdk 14.0`), и AVFoundation тогда отдаёт HLG-кадры в старой шкале (≈ в 3 раза ярче). Приложение (Xcode, SDK 27) видит новую шкалу. Поэтому `tools/video-bench` объявлен `macOS 27`; тесты пакета (`swift test`, SDK 14) HDR не проверяют.
- **Метрика мерцания** `FlickerMetrics`: средние линейные каналы каждого кадра (270 px), `ln(mean + 0.01)`; «добавлено коррекцией» = max по каналам |Δln результата − Δln исходника| между соседними кадрами (кадры смены сцены не считаются).

## video-bench

Папка роликов (MP4, MOV, M4V) → `index.html`: кадры 0/25/50/75 % «до | после» и split, графики таймлайна (усиления каналов, вуаль, 3C, локальный контраст, вибранс, CC; точки — ключевые кадры до сглаживания; пунктир — смены сцены), мерцание по кадрам, замеры (анализ, превью 4K/1080p через AVAssetReader, экспорт, пиковая память) и экспортированные `<имя>-corrected.mp4|mov`.

```bash
swift run -c release --package-path tools/video-bench video-bench samples -o build/video-bench
open build/video-bench/index.html
```

Флаги: `--no-export`, `--compare-strategies` (стратегии LUT: время кадра, экспорт без записи, мерцание), `--strategy perFrame|quantized|keyframeBlend`, `--loop-seconds 60` (зацикленный ролик из самого длинного через `AVMutableComposition` — только замер скорости), `--set tool=value`, `--leak-check N` (N раз анализ + экспорт первого ролика, footprint по проходам, рост после прогрева, порог ≤ 2 МБ). Кадры «до/после» читаются треком через `FrameProcessor`; композиция — только в замере скорости превью. Большие файлы — только в `build/` (gitignored), не в `samples/`.

## engine-bench

Папка кадров (JPEG, HEIC, PNG, TIFF, DNG и другие RAW через `CIRAWFilter`; видео пропускаются) → `index.html` с парами «до | после», значениями `Params` и `Analysis`, временем анализа и рендера; оценки «естественно / плохо» сохраняются в браузере.

```bash
swift run -c release --package-path tools/engine-bench engine-bench samples -o build/bench
open build/bench/index.html
```

Флаги: `--strength 0.8` (Color Correction), `--long-side 2048` (размер рендера), `--set saturation=1.2` (любой инструмент по `Tool.rawValue`, можно несколько), `--compare build/bench-v1` (третья колонка: «до | прошлый прогон | после» — копирует «после» из `index.html` прошлой папки), `--make-synthetic <папка>` (синтетические «подводные» кадры: ColorChecker и «дно» × 3 типа воды + 12 МП).
