import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @ObservedObject var playerSession: PlayerSession

    @Environment(\.colorScheme) private var systemColorScheme
    #if os(iOS)
    @State private var topSafeAreaInset: CGFloat = 0
    #endif

    var body: some View {
        ZStack {
            themeManager.colors.windowBackground
                .ignoresSafeArea()

            #if os(iOS)
            iosTabRootView
            #else
            macOSNavigationRootView
            #endif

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
        .onChange(of: appState.navigationPath) { _, _ in
            syncNavigationHandoff()
        }
        .onContinueUserActivity(HandoffActivityType.watch) { activity in
            HandoffManager.shared.handleIncomingActivity(activity)
        }
        .onContinueUserActivity(HandoffActivityType.viewAnime) { activity in
            HandoffManager.shared.handleIncomingActivity(activity)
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

    #if os(iOS)
    private var iosTabRootView: some View {
        TabView(selection: $appState.selectedTab) {
            ForEach(HomeTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    NavigationStack(path: navigationBinding(for: tab)) {
                        tabRootContainer(for: tab)
                            .navigationDestination(for: AppRoute.self) { route in
                                routeDestinationView(for: route)
                                    .toolbar(.hidden, for: .tabBar)
                            }
                    }
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tabBarMinimizeBehavior(.onScrollDown)
    }
    #else
    private var macOSNavigationRootView: some View {
        NavigationStack(path: $appState.navigationPath) {
            TabView(selection: $appState.selectedTab) {
                ForEach(HomeTab.allCases) { tab in
                    Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                        tabRootContainer(for: tab)
                    }
                }
            }
            .tabViewStyle(.tabBarOnly)
            .navigationTitle("")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { rootToolbarContent }
            .navigationDestination(for: AppRoute.self) { route in
                routeDestinationView(for: route)
            }
        }
    }
    #endif

    private func navigationBinding(for tab: HomeTab) -> Binding<[AppRoute]> {
        Binding(
            get: { appState.selectedTab == tab ? appState.navigationPath : [] },
            set: { newValue in
                if appState.selectedTab == tab {
                    appState.navigationPath = newValue
                }
            }
        )
    }

    private func tabRootContainer(for tab: HomeTab) -> some View {
        tabContent(for: tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(themeManager.colors.viewBackground.ignoresSafeArea())
            #if os(iOS)
            .scrollEdgeEffectHidden(true, for: .top)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.safeAreaInsets.top
            } action: { newTop in
                if newTop > 0 {
                    topSafeAreaInset = newTop
                }
            }
            .overlay(alignment: .top) {
                iosTopBarScrim
            }
            .navigationTitle("")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { rootToolbarContent }
            #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var iosTopBarScrim: some View {
        if topSafeAreaInset > 0 {
            let scrimHeight = topSafeAreaInset + 18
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
                        .init(color: themeManager.colors.windowBackground.opacity(0.92), location: 0.0),
                        .init(color: themeManager.colors.windowBackground.opacity(0.65), location: 0.68),
                        .init(color: themeManager.colors.windowBackground.opacity(0.0), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(height: scrimHeight)
            .frame(maxWidth: .infinity)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }
    #endif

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

        case .download(let item, let translationId, let episodes, let downloadDir):
            DownloadPageView(
                item: item,
                translationId: translationId,
                episodes: episodes,
                downloadDir: downloadDir
            )

        case .player:
            PlayerRouteView(session: playerSession)
        }
    }

    @ViewBuilder
    private func tabContent(for tab: HomeTab) -> some View {
        switch tab {
        case .catalog:
            CatalogTabView()
        case .categories:
            CategoriesTabView()
        case .favorites:
            FavoritesTabView()
        case .search:
            SearchTabView()
        }
    }
}
