<div align="center">

# 🍎 Anime DLP — Apple (macOS, iOS, iPadOS)

**Нативный клиент anime-dlp на SwiftUI (Liquid Glass) + AVKit + PythonKit**

[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE.txt)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange.svg)](project.yml)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2026%2B%20%7C%20iOS%2026%2B%20%7C%20iPadOS%2026%2B-blue.svg)](project.yml)

Единое мультиплатформенное приложение для **macOS 26+**, **iOS 26+** и **iPadOS 26+**
со встроенным **Python 3.14** ([BeeWare `Python-Apple-support`](https://github.com/beeware/Python-Apple-support) + [`PythonKit`](https://github.com/pvieito/PythonKit)),
переиспользующее общее ядро **[anime-dlp/core](https://github.com/anime-dlp/core)**.

</div>

---

## 🧩 Экосистема anime-dlp

| Репозиторий | Назначение |
|-------------|------------|
| **[anime-dlp/core](https://github.com/anime-dlp/core)** | Общее Python-ядро (`anime_dlp.core`) и CLI (`anime-dlp`) |
| **[anime-dlp/anime-dlp-desktop](https://github.com/anime-dlp/anime-dlp-desktop)** | Desktop GUI на **GTK4 + libadwaita + libmpv** (Flatpak + macOS `.dmg`) |
| **[anime-dlp/anime-dlp-apple](https://github.com/anime-dlp/anime-dlp-apple)** *(этот репозиторий)* | Нативный Apple GUI на **SwiftUI + AVKit** для macOS, iOS и iPadOS (`.dmg` + `.ipa`) |
| **[anime-dlp/homebrew-tap](https://github.com/anime-dlp/homebrew-tap)** | Официальный Homebrew tap (`brew tap anime-dlp/tap`) |

---

## ✨ Возможности

- 🪟 **Нативный SwiftUI-интерфейс (Liquid Glass)** с 4 вкладками: «Главное», «Категории» (19 жанров), «Избранное» и «Поиск»
- ▶️ **Встроенный AVKit-плеер** с Picture-in-Picture, **Now Playing / Control Center**, пропуском опенинга и выбором качества
- 🔄 **Apple Handoff** между Mac, iPad и iPhone (продолжение просмотра на другом устройстве)
- ⚡ **Многопоточное скачивание** серий (на iOS/iPadOS файлы доступны в приложении «Файлы» через `UIFileSharingEnabled`)
- 📦 **Полностью автономный бандл** — Python 3.14 XCFramework и зависимости встроены внутрь `.app` / `.ipa`

---

## 🚀 Установка

### macOS (Homebrew)

```bash
brew tap anime-dlp/tap
brew trust anime-dlp/tap   # требуется в Homebrew 7+ для установки Cask
brew install --cask --no-quarantine anime-dlp/tap/anime-dlp
```

> Если приложение установлено без `--no-quarantine` и macOS блокирует первый запуск:
> `xattr -dr com.apple.quarantine /Applications/AnimeDlp.app`
>
> Для скачивания HLS-серий на macOS установите `ffmpeg`: `brew install ffmpeg`.

### macOS (DMG) и iOS / iPadOS (IPA)

Готовые **`AnimeDlp-macOS-*-arm64.dmg`** и **`AnimeDlp-iOS-*-unsigned.ipa`** (для AltStore, SideStore, Sideloadly, TrollStore) публикуются автоматически во вкладке [Releases](https://github.com/anime-dlp/anime-dlp-apple/releases).

---

## 💻 Разработка в Xcode (вместе с локальным `core` или отдельно)

### Требования
- **Xcode 26+** (macOS SDK и iOS SDK)
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)**: `brew install xcodegen`
- **Python 3.14** (`brew install python@3.14`)

### Подключение `anime-dlp/core`
Скрипт `./scripts/prepare_python_runtime.sh` автоматически выбирает источник ядра:
1. Переменная окружения `ANIME_DLP_CORE_PATH`, если задана;
2. Соседняя папка **`../core`** (если рядом склонирован `anime-dlp/core` — идеально для одновременной разработки ядра и SwiftUI!);
3. Иначе скачивает зафиксированный релиз из **`core-version.txt`** (GitHub Releases `anime-dlp/core`).

### Быстрый старт в Xcode

```bash
./scripts/open_xcode.sh
```

Команда скачает/распакует `Python.xcframework` (iOS + macOS), соберёт pure-Python `site-packages`, сгенерирует `AnimeDlp.xcodeproj` из [`project.yml`](project.yml) и откроет проект в Xcode. Выберите **My Mac**, **iPad**, **iPhone** или симулятор и нажмите Run (`⌘R`).

> Для работы **Apple Handoff** между Mac и iPad/iPhone оба устройства должны быть подписаны одним Apple Developer Team ID (подойдёт бесплатный Personal Team) и входить в один Apple ID.

---

## 📦 Сборка из командной строки и тесты

```bash
# Подготовить Python-рантайм и прогнать тесты Python-моста
./scripts/prepare_python_runtime.sh
PYTHONPATH="BuildResources/site-packages" python3 -m unittest tests/test_apple_bridge.py -v

# Сборка macOS Release .app + встроенный --self-test
./scripts/build_macos.sh
# Для подписи вашим Team ID (нужно для Handoff):
DEVELOPMENT_TEAM=<YOUR_TEAM_ID> ./scripts/build_macos.sh

# Упаковка .dmg
./scripts/build_dmg.sh dist/AnimeDlp.app AnimeDlp dist/AnimeDlp-macOS-arm64.dmg

# Сборка unsigned iOS/iPadOS .ipa
./scripts/build_ipa.sh
```

> Версия в `VERSION` и `project.yml` увеличивается автоматически в CI (`.github/workflows/release.yml`).

---

## 📄 Лицензия

Проект распространяется под лицензией [MIT](LICENSE.txt).
