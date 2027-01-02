import Combine
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

enum HomeTab: String, CaseIterable, Identifiable {
    case catalog = "catalog"
    case clips = "clips"
    case categories = "categories"
    case favorites = "favorites"
    case search = "search"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .catalog: return "Главное"
        case .clips: return "Клипы β"
        case .categories: return "Категории"
        case .favorites: return "Избранное"
        case .search: return "Поиск"
        }
    }

    var systemImage: String {
        switch self {
        case .catalog: return "house"
        case .clips: return "play.square.stack"
        case .categories: return "square.grid.2x2"
        case .favorites: return "star"
        case .search: return "magnifyingglass"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var selectedTab: HomeTab = .catalog
    @Published var tabPaths: [HomeTab: [AppRoute]] = [:]

    var navigationPath: [AppRoute] {
        get { tabPaths[selectedTab] ?? [] }
        set { tabPaths[selectedTab] = newValue }
    }

    @Published var showSettingsSheet: Bool = false
    @Published var showAboutSheet: Bool = false

    @Published var toastMessage: String?
    @Published var isRefreshing: Bool = false

    /// Increments when "Обновить" clears caches so tabs reload from network.
    @Published var refreshGeneration: Int = 0
    /// Increments when the first page of the main catalog finishes loading.
    @Published var mainCatalogLoadedGeneration: Int = 0
    /// Increments when favorites or backup change.
    @Published var favoritesGeneration: Int = 0
    /// Increments when watch history changes (player progress / completion / backup import).
    @Published var watchHistoryGeneration: Int = 0
    /// Cached set of favorite shikimori_ids for reactive O(1) lookup in cards & context menus.
    @Published private(set) var favoriteIds: Set<String> = []

    @Published var settings: SettingsDTO
    @Published var downloadDir: String

    let metadata: AppMetadataDTO
    let themeManager: ThemeManager

    var onStartPlayback: ((AnimeItem, TranslationOptionDTO, Int, Int) -> Void)?

    private var toastTask: Task<Void, Never>?
    private var quickActionTask: Task<Void, Never>?

    init(metadata: AppMetadataDTO, initialSettings: SettingsDTO, themeManager: ThemeManager, cliDownloadDir: String? = nil) {
        self.metadata = metadata
        self.settings = initialSettings
        self.themeManager = themeManager
        #if os(iOS)
        // Always resolve the live iOS sandbox Documents directory because iOS rotates
        // the app container UUID across reinstalls/updates and backup imports.
        self.downloadDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path
            ?? metadata.defaultDownloadDir
        #else
        if let cliDownloadDir, !cliDownloadDir.isEmpty {
            self.downloadDir = cliDownloadDir
        } else if !initialSettings.downloadDir.isEmpty {
            self.downloadDir = initialSettings.downloadDir
        } else {
            self.downloadDir = metadata.defaultDownloadDir
        }
        #endif
        themeManager.sync(from: initialSettings)
        self.favoriteIds = Set(PythonBridge.shared.getFavoriteIdsSync())
    }

    var isOnPlayerPage: Bool {
        if case .player = navigationPath.last {
            return true
        }
        return false
    }

    func push(_ route: AppRoute) {
        navigationPath.append(route)
    }

    func pop() {
        if !navigationPath.isEmpty {
            navigationPath.removeLast()
        }
    }

    func openAnimeDetails(_ item: AnimeItem) {
        guard let sid = item.shikimoriId, !sid.isEmpty else {
            showToast("У этого аниме нет shikimori_id, скачивание невозможно")
            return
        }
        push(.details(item))
    }

    func showToast(_ message: String, durationSeconds: Double = 3.0) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            toastMessage = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self?.toastMessage = nil
            }
        }
    }

    func hideToast() {
        toastTask?.cancel()
        toastTask = nil
        if toastMessage != nil {
            withAnimation(.easeOut(duration: 0.18)) {
                toastMessage = nil
            }
        }
    }

    func triggerRefreshAll() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            do {
                try await PythonBridge.shared.clearAllCaches()
                self.refreshGeneration &+= 1
                self.favoritesGeneration &+= 1
                self.watchHistoryGeneration &+= 1
                self.showToast("Кэш очищен, данные обновлены")
            } catch {
                self.showToast("Ошибка очистки кэша: \(error.localizedDescription)")
            }
            self.isRefreshing = false
        }
    }

    func notifyWatchHistoryChanged() {
        watchHistoryGeneration &+= 1
    }

    func notifyMainCatalogLoaded() {
        mainCatalogLoadedGeneration &+= 1
    }

    func notifyFavoritesChanged() {
        favoritesGeneration &+= 1
        refreshFavoriteIds()
    }

    func isFavorite(_ shikimoriId: String?) -> Bool {
        guard let sid = shikimoriId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty else {
            return false
        }
        return favoriteIds.contains(sid)
    }

    func setFavoriteStatus(shikimoriId: String?, isFavorite: Bool) {
        guard let sid = shikimoriId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty else {
            return
        }
        if isFavorite {
            favoriteIds.insert(sid)
        } else {
            favoriteIds.remove(sid)
        }
    }

    func refreshFavoriteIds() {
        Task {
            let ids = await PythonBridge.shared.getFavoriteIds()
            self.favoriteIds = Set(ids)
        }
    }

    func toggleFavorite(_ item: AnimeItem) {
        guard let sid = item.shikimoriId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty else {
            showToast("У этого аниме нет shikimori_id")
            return
        }
        Task {
            do {
                let fav = try await PythonBridge.shared.toggleFavorite(rawItemJson: item.rawItemJson)
                if fav {
                    favoriteIds.insert(sid)
                } else {
                    favoriteIds.remove(sid)
                }
                favoritesGeneration &+= 1
                showToast(fav ? "Добавлено в избранное" : "Удалено из избранного")
            } catch {
                showToast("Ошибка избранного: \(error.localizedDescription)")
            }
        }
    }

    func quickWatch(_ item: AnimeItem) {
        guard let sid = item.shikimoriId, !sid.isEmpty else {
            showToast("У этого аниме нет shikimori_id, просмотр невозможен")
            return
        }
        quickActionTask?.cancel()
        showToast("Подготовка просмотра…", durationSeconds: 10)
        quickActionTask = Task {
            do {
                let details = try await PythonBridge.shared.loadAnimeDetails(rawItemJson: item.rawItemJson)
                guard !Task.isCancelled else { return }
                guard let translation = details.preferredTranslation else {
                    showToast("Нет доступных озвучек")
                    return
                }
                let ep = details.resumeEpisode(for: translation)
                let enriched = details.toEnrichedAnimeItem(fallback: item)
                hideToast()
                Task {
                    await PythonBridge.shared.saveSelectedTranslation(
                        shikimoriId: details.shikimoriId,
                        translationRawJson: translation.rawJson
                    )
                }
                onStartPlayback?(enriched, translation, details.seriesCount, ep)
            } catch is CancellationError {
                return
            } catch {
                showToast("Не удалось открыть просмотр: \(error.localizedDescription)")
            }
        }
    }

    func quickDownloadAll(_ item: AnimeItem) {
        guard let sid = item.shikimoriId, !sid.isEmpty else {
            showToast("У этого аниме нет shikimori_id, скачивание невозможно")
            return
        }
        quickActionTask?.cancel()
        showToast("Подготовка скачивания…", durationSeconds: 10)
        quickActionTask = Task {
            do {
                let details = try await PythonBridge.shared.loadAnimeDetails(rawItemJson: item.rawItemJson)
                guard !Task.isCancelled else { return }
                guard let translation = details.preferredTranslation else {
                    showToast("Нет доступных озвучек")
                    return
                }
                let episodes = details.allDownloadEpisodes(for: translation)
                guard !episodes.isEmpty else {
                    showToast("Нет доступных серий для скачивания")
                    return
                }
                let enriched = details.toEnrichedAnimeItem(fallback: item)
                hideToast()
                Task {
                    await PythonBridge.shared.saveSelectedTranslation(
                        shikimoriId: details.shikimoriId,
                        translationRawJson: translation.rawJson
                    )
                }
                startDownloadFlow(item: enriched, translation: translation, episodes: episodes)
            } catch is CancellationError {
                return
            } catch {
                showToast("Не удалось начать скачивание: \(error.localizedDescription)")
            }
        }
    }

    func startDownloadFlow(item: AnimeItem, translation: TranslationOptionDTO, episodes: [Int]) {
        #if os(macOS)
        if !settings.askDownloadFolder {
            push(
                .download(
                    item: item,
                    translationId: translation.id,
                    episodes: episodes,
                    downloadDir: downloadDir
                )
            )
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Выберите папку для скачивания"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: downloadDir)
        if panel.runModal() == .OK, let folderURL = panel.url {
            push(
                .download(
                    item: item,
                    translationId: translation.id,
                    episodes: episodes,
                    downloadDir: folderURL.path
                )
            )
        }
        #else
        push(
            .download(
                item: item,
                translationId: translation.id,
                episodes: episodes,
                downloadDir: downloadDir
            )
        )
        #endif
    }

    // MARK: - Settings Mutations

    func updateTheme(_ newTheme: AppThemeOption) {
        guard settings.theme != newTheme.rawValue else { return }
        settings.theme = newTheme.rawValue
        themeManager.theme = newTheme
        Task {
            try? await PythonBridge.shared.setSetting(key: "theme", value: newTheme.rawValue)
        }
    }

    func updatePalette(_ newPalette: AppPaletteOption) {
        guard settings.palette != newPalette.rawValue else { return }
        settings.palette = newPalette.rawValue
        themeManager.palette = newPalette
        Task {
            try? await PythonBridge.shared.setSetting(key: "palette", value: newPalette.rawValue)
        }
    }

    func updateAskDownloadFolder(_ ask: Bool) {
        guard settings.askDownloadFolder != ask else { return }
        settings.askDownloadFolder = ask
        Task {
            try? await PythonBridge.shared.setSetting(key: "ask_download_folder", value: ask)
        }
    }

    func updateClipsAutoAdvance(_ enabled: Bool) {
        guard settings.clipsAutoAdvance != enabled else { return }
        settings.clipsAutoAdvance = enabled
        Task {
            try? await PythonBridge.shared.setSetting(key: "clips_auto_advance", value: enabled)
        }
    }

    func updateClipsPrefetch(_ enabled: Bool) {
        guard settings.clipsPrefetch != enabled else { return }
        settings.clipsPrefetch = enabled
        Task {
            try? await PythonBridge.shared.setSetting(key: "clips_prefetch", value: enabled)
        }
    }

    func updateDownloadDir(_ newPath: String) {
        settings.downloadDir = newPath
        downloadDir = newPath
        Task {
            try? await PythonBridge.shared.setSetting(key: "download_dir", value: newPath)
        }
    }

    func resetDownloadDirToDefault() {
        Task {
            if let defDir = try? await PythonBridge.shared.resetDownloadDir(), !defDir.isEmpty {
                settings.downloadDir = defDir
                downloadDir = defDir
                showToast("Папка загрузок сброшена по умолчанию")
            }
        }
    }

    func applyImportedSettings(_ imported: SettingsDTO) {
        settings = imported
        #if os(iOS)
        downloadDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path
            ?? metadata.defaultDownloadDir
        #else
        downloadDir = imported.downloadDir.isEmpty ? metadata.defaultDownloadDir : imported.downloadDir
        #endif
        themeManager.sync(from: imported)
        favoritesGeneration &+= 1
        watchHistoryGeneration &+= 1
        refreshFavoriteIds()
    }
}
