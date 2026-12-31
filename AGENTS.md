# anime-dlp-apple — Архитектура и инструкции

Единый нативный мультиплатформенный клиент **anime-dlp** для **macOS 26+**, **iOS 26+** и **iPadOS 26+** на базе SwiftUI (Liquid Glass), AVKit, MediaPlayer (Now Playing), Apple Handoff и встроенного Python 3.14 (BeeWare `Python.xcframework` + `PythonKit`).

Бизнес-логика (Kodik API, скачивание, избранное, история, настройки, `formatting`, `prefetch`, `refresh`, `genre_posters`) берётся из [`anime-dlp/core`](https://github.com/anime-dlp/core).

## Структура
```
anime-dlp-apple/
├── VERSION                  # Единственный источник версии Apple-клиента (синхронизируется с project.yml)
├── core-version.txt         # Зафиксированный тег anime-dlp/core для CI
├── project.yml              # Декларативная конфигурация единого Xcode-проекта (XcodeGen)
├── Info.plist               # Генерируемый Info.plist (NSUserActivityTypes, UIFileSharingEnabled, UIBackgroundModes)
├── Assets.xcassets/         # 3D-иконки (Light/Dark/Tinted) и AboutAppIcon
├── Sources/AnimeDlp/        # SwiftUI-код, Bridge/PythonBridge.swift, Resources/apple_bridge.py, Platform/, Player/, Views/
├── scripts/
│   ├── prepare_python_runtime.sh  # BeeWare Python 3.14 XCFramework + pure-Python site-packages (автодетект ../core)
│   ├── xcode_install_python.sh    # Xcode Build Phase (iOS .fwork / macOS site-packages)
│   ├── open_xcode.sh              # Подготовка + xcodegen + открытие AnimeDlp.xcodeproj
│   ├── build_macos.sh             # Сборка Release dist/AnimeDlp.app + --self-test
│   ├── build_dmg.sh               # Создание .dmg
│   ├── build_ipa.sh               # Сборка unsigned Release dist/AnimeDlp.ipa
│   └── bump_version.py            # Инкремент patch в VERSION и project.yml (вызывается в CI)
└── tests/
    └── test_apple_bridge.py       # Unit-тесты Python-моста apple_bridge.py
```

## Правила разработки
- Вся Python-логика в `site-packages` должна оставаться **100% pure-Python** (ноль `.so` файлов — проверяется в `prepare_python_runtime.sh` и `build_ipa.sh`).
- При локальной разработке держите соседнюю папку `../core` (или задайте `ANIME_DLP_CORE_PATH`) — `prepare_python_runtime.sh` и `PythonBridge.swift` подхватят её автоматически.
- Версию в `VERSION` и `project.yml` вручную не бампать — это делает `.github/workflows/release.yml`.
- При просьбе подготовить релиз обязательно составлять подробный changelog (на русском языке, со списком всех изменений релиза) и записывать его в описание созданного GitHub Release.
