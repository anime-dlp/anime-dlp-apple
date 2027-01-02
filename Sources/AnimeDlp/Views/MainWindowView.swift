import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @ObservedObject var playerSession: PlayerSession

    @Environment(\.colorScheme) private var systemColorScheme
    @StateObject private var mainClipsViewModel = ShortsFeedViewModel()
    @State private var clipsPrefetchTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            themeManager.colors.windowBackground
                .ignoresSafeArea()

            tabNavigationRootView

            // Persistent AVPlayerView + Liquid Glass overlay host:
            // Stays mounted in NSWindow when PiP is active so pressing Back never kills native PiP!
            if appState.isOnPlayerPage || playerSession.isPiPActive {
                NativeAVPlayerView(session: playerSession)
                    .id("persistent-avplayer-host")
                    .frame(
                        maxWidth: appState.isOnPlayerPage ? .infinity : 1,
                        maxHeight: appState.isOnPlayerPage ? .infinity : 1
                    )
                    .opacity(appState.isOnPlayerPage ? 1.0 : 0.001)
                    .allowsHitTesting(appState.isOnPlayerPage)
            }

            // Floating Liquid Glass Toast Overlay
            if let toast = appState.toastMessage {
                VStack {
                    Spacer()
                    LiquidGlassToastBanner(message: toast)
                        .padding(.bottom, appState.isOnPlayerPage ? 92 : 24)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(100)
                .allowsHitTesting(false)
            }
        }
        .tint(themeManager.colors.accent)
        .preferredColorScheme(themeManager.preferredColorScheme)
        .sheet(isPresented: $appState.showSettingsSheet) {
            SettingsSheetView()
                .environmentObject(appState)
                .environmentObject(themeManager)
        }
        .sheet(isPresented: $appState.showAboutSheet) {
            AboutSheetView()
                .environmentObject(appState)
                .environmentObject(themeManager)
        }
        .onChange(of: appState.selectedTab) { _, newTab in
            if newTab == .favorites {
                appState.notifyFavoritesChanged()
            }
            syncNavigationHandoff()
        }
        .onAppear { [playerSession, appState] in
            themeManager.updateSystemColorScheme(systemColorScheme)
            appState.onStartPlayback = { [weak playerSession, weak appState] playItem, tr, sc, ep in
                guard let playerSession, let appState else { return }
                playerSession.open(
                    item: playItem,
                    translation: tr,
                    seriesCount: sc,
                    episode: ep,
                    appState: appState
                )
            }
            HandoffManager.shared.registerIncomingHandler { activity in
                if activity.activityType == HandoffActivityType.watch {
                    handleContinueWatchActivity(activity)
                } else if activity.activityType == HandoffActivityType.viewAnime {
                    handleContinueViewAnimeActivity(activity)
                }
            }
            syncNavigationHandoff()
        }
        .onChange(of: systemColorScheme) { _, newScheme in
            themeManager.updateSystemColorScheme(newScheme)
        }
        .onChange(of: appState.tabPaths) { _, _ in
            syncNavigationHandoff()
        }
        .onChange(of: appState.refreshGeneration) { _, _ in
            clipsPrefetchTask?.cancel()
            clipsPrefetchTask = nil
            if isClipsActivelyVisible {
                mainClipsViewModel.restartFeed()
            } else {
                mainClipsViewModel.clearLoadedClips()
            }
        }
        .onChange(of: appState.mainCatalogLoadedGeneration) { _, _ in
            scheduleLowPriorityClipsPrefetch()
        }
        .onChange(of: appState.settings.clipsPrefetch) { _, enabled in
            if enabled {
                scheduleLowPriorityClipsPrefetch()
            } else {
                clipsPrefetchTask?.cancel()
                clipsPrefetchTask = nil
                Task {
                    await PythonBridge.shared.cancelShortsPrefetch(clearQueue: true)
                }
                if mainClipsViewModel.isPrewarmedOnly {
                    mainClipsViewModel.clearLoadedClips()
                }
            }
        }
        .onChange(of: isClipsActivelyVisible) { _, active in
            if active {
                clipsPrefetchTask?.cancel()
                clipsPrefetchTask = nil
            }
        }
        .onContinueUserActivity(HandoffActivityType.watch) { activity in
            HandoffManager.shared.handleIncomingActivity(activity)
        }
        .onContinueUserActivity(HandoffActivityType.viewAnime) { activity in
            HandoffManager.shared.handleIncomingActivity(activity)
        }
    }

    private func scheduleLowPriorityClipsPrefetch() {
        clipsPrefetchTask?.cancel()
        clipsPrefetchTask = nil
        guard appState.settings.clipsPrefetch,
              !isClipsActivelyVisible,
              !mainClipsViewModel.hasActiveOrLoadedClips,
              !appState.isRefreshing else {
            return
        }

        let startRefreshGen = appState.refreshGeneration
        clipsPrefetchTask = Task(priority: .background) {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled,
                  appState.refreshGeneration == startRefreshGen,
                  appState.settings.clipsPrefetch,
                  !isClipsActivelyVisible,
                  !mainClipsViewModel.hasActiveOrLoadedClips,
                  !appState.isRefreshing else {
                return
            }

            let started = await PythonBridge.shared.startShortsPrefetch(count: 4, preferredQuality: 720)
            guard started, !Task.isCancelled else { return }

            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled,
                      appState.refreshGeneration == startRefreshGen,
                      appState.settings.clipsPrefetch,
                      !isClipsActivelyVisible,
                      !mainClipsViewModel.hasActiveOrLoadedClips,
                      !appState.isRefreshing else {
                    return
                }
                let status = await PythonBridge.shared.getShortsPrefetchStatus()
                if status.readyCount >= 1 && status.infoPrefetchIdle {
                    guard !Task.isCancelled,
                          appState.refreshGeneration == startRefreshGen,
                          appState.settings.clipsPrefetch,
                          !isClipsActivelyVisible,
                          !mainClipsViewModel.hasActiveOrLoadedClips,
                          !appState.isRefreshing else {
                        return
                    }
                    await mainClipsViewModel.prewarmFirstClipSilently()
                    return
                }
            }
        }
    }

    private func syncNavigationHandoff() {
        // While watching (including connecting or PiP), PlayerSession owns the active watch Handoff activity.
        if appState.isOnPlayerPage || playerSession.hasActiveSession { return }
        if case .details(let item) = appState.navigationPath.last {
            HandoffManager.shared.advertiseViewingAnime(item: item)
        } else {
            HandoffManager.shared.invalidate()
        }
    }

    private func handleContinueWatchActivity(_ activity: NSUserActivity) {
        guard let userInfo = activity.userInfo,
              let payload = WatchHandoffPayload.from(userInfo: userInfo) else {
            return
        }
        let item = payload.makeAnimeItem()
        let translation = payload.makeTranslationOption()

        // Preserve received progress & translation locally so Back -> Details shows it immediately.
        if payload.position >= 1.0 {
            PythonBridge.shared.saveWatchPosition(
                shikimoriId: payload.shikimoriId,
                episode: payload.episode,
                position: payload.position,
                duration: 0,
                seriesCount: payload.seriesCount
            )
        }
        Task {
            await PythonBridge.shared.saveSelectedTranslation(
                shikimoriId: payload.shikimoriId,
                translationRawJson: payload.translationRawJson
            )
        }

        // Put DetailsPage right behind Player so pressing Back opens the anime's page cleanly.
        appState.navigationPath = [.details(item)]
        playerSession.open(
            item: item,
            translation: translation,
            seriesCount: payload.seriesCount,
            episode: payload.episode,
            appState: appState,
            startAt: payload.position,
            preferredQuality: payload.quality,
            autoplay: payload.wasPlaying
        )
    }

    private func handleContinueViewAnimeActivity(_ activity: NSUserActivity) {
        guard let userInfo = activity.userInfo,
              let payload = ViewAnimeHandoffPayload.from(userInfo: userInfo) else {
            return
        }
        let item = payload.makeAnimeItem()
        appState.navigationPath = [.details(item)]
    }

    private var tabNavigationRootView: some View {
        TabView(selection: $appState.selectedTab) {
            ForEach(HomeTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    NavigationStack(path: navigationBinding(for: tab)) {
                        tabRootContainer(for: tab)
                            .navigationDestination(for: AppRoute.self) { route in
                                routeDestinationView(for: route)
                            }
                    }
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
        .adaptiveTabBarMinimize()
    }

    private func navigationBinding(for tab: HomeTab) -> Binding<[AppRoute]> {
        Binding(
            get: { appState.tabPaths[tab] ?? [] },
            set: { appState.tabPaths[tab] = $0 }
        )
    }

    private var isClipsActivelyVisible: Bool {
        appState.selectedTab == .clips
            && (appState.tabPaths[.clips]?.isEmpty ?? true)
            && !appState.isOnPlayerPage
            && !appState.showSettingsSheet
            && !appState.showAboutSheet
    }

    private var isAnimeClipsRouteActive: Bool {
        if case .animeClips = appState.navigationPath.last {
            return !appState.isOnPlayerPage
                && !appState.showSettingsSheet
                && !appState.showAboutSheet
        }
        return false
    }

    private func tabRootContainer(for tab: HomeTab) -> some View {
        let base = tabContent(for: tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background((tab == .clips ? Color.black : themeManager.colors.viewBackground).ignoresSafeArea())
            .navigationTitle("")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { rootToolbarContent }

        if tab == .clips {
            #if os(iOS)
            return AnyView(
                base
                    .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            )
            #else
            return AnyView(base)
            #endif
        }
        return AnyView(base.iosTopBarScrim(windowBackground: themeManager.colors.windowBackground))
    }

    @ToolbarContentBuilder
    private var rootToolbarContent: some ToolbarContent {
        #if os(macOS)
        ToolbarItemGroup(placement: .navigation) {
            Button {
                appState.showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Настройки (⌘,)")

            Button {
                appState.showAboutSheet = true
            } label: {
                Image(systemName: "info.circle")
            }
            .help("О программе")
        }
        #else
        ToolbarItemGroup(placement: .topBarLeading) {
            Button {
                appState.showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
            }

            Button {
                appState.showAboutSheet = true
            } label: {
                Image(systemName: "info.circle")
            }
        }
        #endif

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 8) {
                if playerSession.isPiPActive && !appState.isOnPlayerPage {
                    Button {
                        playerSession.restorePlayerPageFromPiP()
                    } label: {
                        Label("К плееру", systemImage: "pip.exit")
                    }
                    .help("Вернуться на экран плеера")
                }

                Button {
                    appState.triggerRefreshAll()
                } label: {
                    if appState.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(appState.isRefreshing)
                .help("Обновить и очистить кэш (⌘R)")
            }
        }
    }

    @ViewBuilder
    private func routeDestinationView(for route: AppRoute) -> some View {
        switch route {
        case .genre(let genre):
            GenrePageView(genre: genre)
                .iosTopBarScrim(windowBackground: themeManager.colors.windowBackground)

        case .details(let item):
            DetailsPageView(initialItem: item) { playItem, tr, sc, ep in
                playerSession.open(
                    item: playItem,
                    translation: tr,
                    seriesCount: sc,
                    episode: ep,
                    appState: appState
                )
            }
            .iosTopBarScrim(windowBackground: themeManager.colors.windowBackground)

        case .animeClips(let item, let translation):
            ScopedClipsRouteView(
                isTabActive: isAnimeClipsRouteActive,
                scopedAnime: item,
                scopedTranslation: translation
            )
            .hideTabBarInPlayer()
            #if os(iOS)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            #endif

        case .reviews(let title, let shikimoriId, let shikimoriUrl, let score, let votes):
            ReviewsPageView(
                animeTitle: title,
                shikimoriId: shikimoriId,
                shikimoriUrl: shikimoriUrl,
                score: score,
                votes: votes
            )
            .iosTopBarScrim(windowBackground: themeManager.colors.windowBackground)

        case .download(let item, let translationId, let episodes, let downloadDir):
            DownloadPageView(
                item: item,
                translationId: translationId,
                episodes: episodes,
                downloadDir: downloadDir
            )
            .iosTopBarScrim(windowBackground: themeManager.colors.windowBackground)

        case .player:
            PlayerRouteView(session: playerSession)
                .hideTabBarInPlayer()
        }
    }

    @ViewBuilder
    private func tabContent(for tab: HomeTab) -> some View {
        switch tab {
        case .catalog:
            CatalogTabView()
        case .clips:
            ClipsTabView(viewModel: mainClipsViewModel, isTabActive: isClipsActivelyVisible)
        case .categories:
            CategoriesTabView()
        case .favorites:
            FavoritesTabView()
        case .search:
            SearchTabView()
        }
    }
}

private extension View {
    @ViewBuilder
    func adaptiveTabBarMinimize() -> some View {
        #if os(iOS)
        self.tabBarMinimizeBehavior(.onScrollDown)
        #else
        self
        #endif
    }

    @ViewBuilder
    func hideTabBarInPlayer() -> some View {
        #if os(iOS)
        self.toolbar(.hidden, for: .tabBar)
        #else
        self
        #endif
    }

    @ViewBuilder
    func iosTopBarScrim(windowBackground: Color) -> some View {
        #if os(iOS)
        self.modifier(IOSTopBarScrimModifier(windowBackground: windowBackground))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct IOSTopBarScrimModifier: ViewModifier {
    let windowBackground: Color

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(true, for: .top)
            .overlay(alignment: .top) {
                GeometryReader { proxy in
                    let topInset = proxy.safeAreaInsets.top
                    if topInset > 0 {
                        let scrimHeight = topInset + 18
                        ZStack(alignment: .top) {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .mask(
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black, location: 0.0),
                                            .init(color: .black.opacity(0.88), location: 0.65),
                                            .init(color: .clear, location: 1.0),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                            LinearGradient(
                                stops: [
                                    .init(color: windowBackground.opacity(0.92), location: 0.0),
                                    .init(color: windowBackground.opacity(0.65), location: 0.68),
                                    .init(color: windowBackground.opacity(0.0), location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .frame(height: scrimHeight)
                        .frame(maxWidth: .infinity)
                        .ignoresSafeArea(edges: .top)
                    }
                }
                .allowsHitTesting(false)
            }
    }
}
#endif
