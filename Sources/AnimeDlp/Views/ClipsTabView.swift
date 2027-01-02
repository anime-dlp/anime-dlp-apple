import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ScopedClipsRouteView: View {
    let isTabActive: Bool
    @StateObject private var viewModel: ShortsFeedViewModel

    init(
        isTabActive: Bool,
        scopedAnime: AnimeItem,
        scopedTranslation: TranslationOptionDTO?
    ) {
        self.isTabActive = isTabActive
        _viewModel = StateObject(
            wrappedValue: ShortsFeedViewModel(
                scopedAnime: scopedAnime,
                scopedTranslation: scopedTranslation
            )
        )
    }

    var body: some View {
        ClipsTabView(viewModel: viewModel, isTabActive: isTabActive)
    }
}

struct ClipsTabView: View {
    @ObservedObject var viewModel: ShortsFeedViewModel
    let isTabActive: Bool

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var commentsClip: ShortsClipDTO?
    @State private var resnapToken: Int = 0

    private var scopedAnime: AnimeItem? {
        viewModel.scopedAnime
    }

    private var effectivelyActive: Bool {
        isTabActive && scenePhase == .active && commentsClip == nil
    }

    private var loadingText: String {
        if let scopedAnime {
            return "Подбираем клипы из «\(scopedAnime.title)»…"
        }
        return "Подбираем клипы…"
    }

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size
            let isCompactHeight = containerSize.height < 640

            ZStack {
                Color.black.ignoresSafeArea()

                if viewModel.isInitialLoading && viewModel.clips.isEmpty {
                    VStack(spacing: 14) {
                        ProgressView()
                            .controlSize(.large)
                            .tint(.white)
                        Text(loadingText)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                } else if let err = viewModel.errorMessage, viewModel.clips.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "play.slash")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.75))
                        Text(err)
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button("Повторить") {
                            viewModel.restartFeed()
                        }
                        .buttonStyle(GlassPillButtonStyle())
                    }
                } else {
                    GeometryReader { scrollGeo in
                        let scrollSize = scrollGeo.size
                        let shouldCropToVertical = self.shouldCropToVertical(containerSize: scrollSize)

                        ScrollViewReader { scrollProxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                LazyVStack(spacing: 0) {
                                    ForEach(viewModel.clips) { clip in
                                        let slot = viewModel.playerPool.slot(for: clip)
                                        ClipCardView(
                                            clip: clip,
                                            slot: slot,
                                            playerPool: viewModel.playerPool,
                                            commentsCount: viewModel.topicMetaBySid[clip.shikimoriId]?.commentsCount,
                                            shouldCropToVertical: shouldCropToVertical,
                                            isCompactHeight: isCompactHeight,
                                            isFavorite: appState.isFavorite(clip.shikimoriId),
                                            autoAdvance: appState.settings.clipsAutoAdvance,
                                            onLikeToggle: { viewModel.toggleLike(for: clip.clipId) },
                                            onDoubleTapLike: { viewModel.setLike(for: clip.clipId) },
                                            onDislikeToggle: { viewModel.toggleDislike(for: clip.clipId) },
                                            onOpenComments: { commentsClip = clip },
                                            onOpenAnime: {
                                                if scopedAnime != nil {
                                                    viewModel.playerPool.pauseActive()
                                                    appState.pop()
                                                } else {
                                                    viewModel.recordOpenAnime(for: clip)
                                                    appState.openAnimeDetails(clip.toAnimeItem())
                                                }
                                            },
                                            onToggleFavorite: { appState.toggleFavorite(clip.toAnimeItem()) },
                                            onToggleAutoAdvance: {
                                                appState.updateClipsAutoAdvance(!appState.settings.clipsAutoAdvance)
                                            },
                                            onSkipClip: { viewModel.goNext() }
                                        )
                                        .frame(width: scrollSize.width, height: scrollSize.height)
                                        .id(clip.clipId)
                                    }
                                }
                                .scrollTargetLayout()
                                #if os(iOS)
                                .background(
                                    ShortsScrollViewConfigurator(
                                        activeIndex: viewModel.activeIndex ?? 0,
                                        pageHeight: scrollSize.height,
                                        resnapToken: resnapToken
                                    )
                                )
                                #endif
                            }
                            .contentMargins(.all, 0, for: .scrollContent)
                            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                            .scrollPosition(id: $viewModel.activeClipId, anchor: .top)
                            .frame(width: scrollSize.width, height: scrollSize.height)
                            .clipped()
                            .onChange(of: scenePhase) { _, phase in
                                if phase == .active {
                                    resnapToken &+= 1
                                    snapScrollToActive(proxy: scrollProxy)
                                }
                            }
                            .onChange(of: scrollSize) { _, _ in
                                resnapToken &+= 1
                                snapScrollToActive(proxy: scrollProxy)
                            }
                        }
                    }
                    .ignoresSafeArea(edges: .top)

                    #if os(macOS)
                    macOSFloatingNavArrows(isCompactHeight: isCompactHeight)
                    #endif
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        #if os(macOS)
        .focusable()
        .onKeyPress(.downArrow) {
            viewModel.goNext()
            return .handled
        }
        .onKeyPress(.upArrow) {
            viewModel.goPrevious()
            return .handled
        }
        .onKeyPress(.space) {
            if let id = viewModel.activeClipId {
                viewModel.playerPool.slots[id]?.togglePlayPause()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "mM")) { _ in
            viewModel.playerPool.toggleMute()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "lL")) { _ in
            if let id = viewModel.activeClipId {
                viewModel.toggleLike(for: id)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "dD")) { _ in
            if let id = viewModel.activeClipId {
                viewModel.toggleDislike(for: id)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "cC")) { _ in
            if let clip = viewModel.activeClip {
                commentsClip = clip
                return .handled
            }
            return .ignored
        }
        #endif
        .sheet(item: $commentsClip) { clip in
            ShortsCommentsSheetView(
                animeTitle: clip.title,
                shikimoriId: clip.shikimoriId,
                shikimoriUrl: clip.shikimoriUrl,
                onTotalCountLoaded: { count in
                    viewModel.updateTopicCommentsCount(shikimoriId: clip.shikimoriId, count: count)
                }
            )
            .environmentObject(themeManager)
            #if os(iOS)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #endif
        }
        .onAppear {
            if isTabActive {
                viewModel.markEnteredByUser()
            }
            viewModel.configure(
                autoAdvance: appState.settings.clipsAutoAdvance,
                allowedToPlay: isTabActive && scenePhase == .active
            )
            if isTabActive {
                viewModel.startIfNeeded()
            }
        }
        .onChange(of: viewModel.activeClipId) { _, newId in
            viewModel.handleActiveClipChanged(to: newId)
        }
        .onChange(of: effectivelyActive) { _, active in
            // При открытой шторке комментариев не ставим клип на паузу (как в YouTube Shorts)
            let canPlay = isTabActive && scenePhase == .active
            viewModel.configure(autoAdvance: appState.settings.clipsAutoAdvance, allowedToPlay: canPlay)
            if !active && !(isTabActive && scenePhase == .active) {
                viewModel.playerPool.pauseForBackground()
            }
        }
        .onChange(of: isTabActive) { _, active in
            if active {
                viewModel.markEnteredByUser()
            }
            viewModel.configure(
                autoAdvance: appState.settings.clipsAutoAdvance,
                allowedToPlay: active && scenePhase == .active
            )
            if active {
                viewModel.startIfNeeded()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            viewModel.configure(
                autoAdvance: appState.settings.clipsAutoAdvance,
                allowedToPlay: isTabActive && phase == .active
            )
        }
        .onChange(of: appState.settings.clipsAutoAdvance) { _, autoAdv in
            viewModel.configure(
                autoAdvance: autoAdv,
                allowedToPlay: isTabActive && scenePhase == .active
            )
        }
        .onChange(of: appState.refreshGeneration) { _, _ in
            guard scopedAnime != nil else { return }
            if isTabActive {
                viewModel.restartFeed()
            } else {
                viewModel.clearLoadedClips()
            }
        }
        .onDisappear {
            if scopedAnime != nil {
                viewModel.shutdown()
            }
        }
    }

    #if os(macOS)
    private func macOSFloatingNavArrows(isCompactHeight: Bool) -> some View {
        let buttonSize: CGFloat = isCompactHeight ? 38 : 44
        let iconFont: Font = isCompactHeight ? .body.weight(.semibold) : .title3.weight(.semibold)

        return VStack(spacing: isCompactHeight ? 8 : 10) {
            Button {
                viewModel.goPrevious()
            } label: {
                Image(systemName: "chevron.up")
                    .font(iconFont)
                    .foregroundStyle(.white)
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.black.opacity(0.36)).interactive(), in: .circle)
            .disabled(!viewModel.canGoPrevious)
            .opacity(viewModel.canGoPrevious ? 1.0 : 0.35)
            .help("Предыдущий клип (↑)")

            Button {
                viewModel.goNext()
            } label: {
                Image(systemName: "chevron.down")
                    .font(iconFont)
                    .foregroundStyle(.white)
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.black.opacity(0.36)).interactive(), in: .circle)
            .disabled(!viewModel.canGoNext && !viewModel.isLoadingMore)
            .opacity(viewModel.canGoNext ? 1.0 : 0.45)
            .help("Следующий клип (↓)")
        }
        .frame(width: 58)
        .padding(.top, isCompactHeight ? 10 : 16)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
    #endif

    private func snapScrollToActive(proxy: ScrollViewProxy) {
        guard let activeId = viewModel.activeClipId else { return }
        Task { @MainActor in
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                proxy.scrollTo(activeId, anchor: .top)
            }
        }
    }

    private func shouldCropToVertical(containerSize: CGSize) -> Bool {
        #if os(macOS)
        return false
        #else
        let isMobileWidth = (horizontalSizeClass == .compact || containerSize.width < 560)
        return isMobileWidth && containerSize.height > containerSize.width
        #endif
    }
}

private struct ClipCardView: View {
    let clip: ShortsClipDTO
    @ObservedObject var slot: ShortsPlayerSlot
    @ObservedObject var playerPool: ShortsPlayerPool
    let commentsCount: Int?
    let shouldCropToVertical: Bool
    let isCompactHeight: Bool
    let isFavorite: Bool
    let autoAdvance: Bool

    let onLikeToggle: () -> Void
    let onDoubleTapLike: () -> Void
    let onDislikeToggle: () -> Void
    let onOpenComments: () -> Void
    let onOpenAnime: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleAutoAdvance: () -> Void
    let onSkipClip: () -> Void

    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.openURL) private var openURL

    @State private var showCenterBadge: Bool = false
    @State private var centerBadgeSymbol: String = "play.fill"
    @State private var centerBadgeColor: Color = .white
    @State private var centerBadgeTask: Task<Void, Never>?
    @State private var isScrubbing: Bool = false
    @State private var scrubFraction: Double = 0.0

    private var isLiked: Bool { clip.reaction == "like" }
    private var isDisliked: Bool { clip.reaction == "dislike" }

    private var displayFraction: Double {
        if isScrubbing { return scrubFraction }
        guard slot.clipDuration > 0 else { return 0 }
        return max(0, min(1, slot.relativePosition / slot.clipDuration))
    }

    var body: some View {
        ZStack {
            Color.black

            // Видео-слой (адаптивный кроп: iPhone portrait -> AspectFill, iPad/macOS -> Aspect)
            ShortsVideoLayerView(
                player: slot.player,
                shouldCropToVertical: shouldCropToVertical
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Постер до первого готового кадра
            if !slot.isReady {
                CachedPosterView(posterUrl: clip.posterUrl, placeholderFont: .largeTitle)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 320)
                    .opacity(0.28)
                    .blur(radius: 18)
                    .allowsHitTesting(false)
            }

            // Градиенты для читаемости оверлеев (в стиле YouTube Shorts)
            legibilityGradients
                .allowsHitTesting(false)

            // Поверхность жестов: одиночный тап -> play/pause, двойной тап -> лайк
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    onDoubleTapLike()
                    flashCenterBadge(symbol: "hand.thumbsup.fill", color: themeManager.colors.accent)
                }
                .onTapGesture(count: 1) {
                    let willPause = slot.isPlaying
                    slot.togglePlayPause()
                    flashCenterBadge(
                        symbol: willPause ? "pause.fill" : "play.fill",
                        color: .white
                    )
                }

            // Центральная индикация загрузки / ошибки / play-pause
            centerStateOverlay

            // Правая колонка YouTube Shorts + нижний левый блок метаданных + полоса прогресса
            VStack(spacing: 0) {
                Spacer()

                HStack(alignment: .bottom, spacing: 12) {
                    bottomLeftMetadata
                    Spacer(minLength: 8)
                    rightActionRail
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

                shortsScrubber
                    .padding(.horizontal, 10)
                    .padding(.bottom, scrubberBottomPadding)
            }
        }
    }

    private var scrubberBottomPadding: CGFloat {
        #if os(iOS)
        return 10
        #else
        return 8
        #endif
    }

    private var legibilityGradients: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.55), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 110)

            Spacer()

            LinearGradient(
                colors: [.clear, .black.opacity(0.45), .black.opacity(0.82)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 240)
        }
    }

    @ViewBuilder
    private var centerStateOverlay: some View {
        if let err = slot.errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 30))
                    .foregroundStyle(.orange)
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button("Повторить") {
                        slot.retry()
                    }
                    .buttonStyle(GlassPillButtonStyle())
                    Button("Пропустить") {
                        onSkipClip()
                    }
                    .buttonStyle(GlassPillButtonStyle())
                }
            }
            .padding(20)
            .glassEffect(.regular.tint(.black.opacity(0.55)), in: .rect(cornerRadius: 18))
            .padding(.horizontal, 28)
        } else if slot.isBuffering {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
                .allowsHitTesting(false)
        } else if showCenterBadge {
            Image(systemName: centerBadgeSymbol)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(centerBadgeColor)
                .frame(width: 78, height: 78)
                .glassEffect(.regular.tint(.black.opacity(0.45)), in: .circle)
                .transition(.scale(scale: 0.7).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    private var rightActionRail: some View {
        let buttonSize: CGFloat = isCompactHeight ? 38 : 44
        let iconFont: Font = isCompactHeight ? .body.weight(.semibold) : .title3.weight(.semibold)
        let labelSpacing: CGFloat = isCompactHeight ? 2 : 4

        return VStack(spacing: isCompactHeight ? 8 : 14) {
            shortsActionButton(
                symbol: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
                label: "Нравится",
                tint: isLiked ? themeManager.colors.accent : .white,
                buttonSize: buttonSize,
                iconFont: iconFont,
                labelSpacing: labelSpacing,
                action: onLikeToggle
            )

            shortsActionButton(
                symbol: isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                label: "Не моё",
                tint: isDisliked ? .red : .white,
                buttonSize: buttonSize,
                iconFont: iconFont,
                labelSpacing: labelSpacing,
                action: onDislikeToggle
            )

            shortsActionButton(
                symbol: "text.bubble.fill",
                label: commentsBadgeLabel,
                tint: .white,
                buttonSize: buttonSize,
                iconFont: iconFont,
                labelSpacing: labelSpacing,
                action: onOpenComments
            )

            // Кнопка «Перейти к аниме» с мини-постером
            Button(action: onOpenAnime) {
                VStack(spacing: labelSpacing) {
                    CachedPosterView(posterUrl: clip.posterUrl, placeholderFont: .caption)
                        .frame(width: buttonSize, height: buttonSize)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(.white.opacity(0.75), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                    Text("Аниме")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 3)
                }
            }
            .buttonStyle(.plain)
            .help("Открыть страницу аниме")

            shortsActionButton(
                symbol: playerPool.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: playerPool.isMuted ? "Без звука" : "Звук",
                tint: .white,
                buttonSize: buttonSize,
                iconFont: iconFont,
                labelSpacing: labelSpacing,
                action: { playerPool.toggleMute() }
            )

            Menu {
                Button {
                    onToggleAutoAdvance()
                } label: {
                    Label(
                        autoAdvance ? "Автопереход: Вкл" : "Автопереход: Выкл",
                        systemImage: autoAdvance ? "checkmark.circle.fill" : "repeat"
                    )
                }

                Button {
                    onToggleFavorite()
                } label: {
                    Label(
                        isFavorite ? "Убрать из избранного" : "В избранное",
                        systemImage: isFavorite ? "star.slash" : "star"
                    )
                }

                if clip.qualities.count > 1 {
                    Menu {
                        ForEach(clip.qualities, id: \.self) { q in
                            Button {
                                slot.switchQuality(q)
                            } label: {
                                if q == slot.activeQuality {
                                    Label("\(q)p", systemImage: "checkmark")
                                } else {
                                    Text("\(q)p")
                                }
                            }
                        }
                    } label: {
                        Label("Качество (\(slot.activeQuality)p)", systemImage: "slider.horizontal.3")
                    }
                }

                if let shikiURL = clip.resolvedShikimoriURL {
                    Button {
                        openURL(shikiURL)
                    } label: {
                        Label("Открыть на Shikimori", systemImage: "safari")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(iconFont)
                    .foregroundStyle(.white)
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(.circle)
                    .glassEffect(.regular.tint(.black.opacity(0.38)).interactive(), in: .circle)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .frame(minWidth: 58)
        .padding(.bottom, 6)
    }

    private func shortsActionButton(
        symbol: String,
        label: String,
        tint: Color,
        buttonSize: CGFloat,
        iconFont: Font,
        labelSpacing: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: labelSpacing) {
                Image(systemName: symbol)
                    .font(iconFont)
                    .foregroundStyle(tint)
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(.circle)
                    .glassEffect(.regular.tint(.black.opacity(0.38)).interactive(), in: .circle)

                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.75), radius: 3)
            }
        }
        .buttonStyle(.plain)
    }

    private var commentsBadgeLabel: String {
        guard let commentsCount, commentsCount > 0 else { return "Комм." }
        if commentsCount >= 1000 {
            return String(format: "%.1fK", Double(commentsCount) / 1000.0)
        }
        return "\(commentsCount)"
    }

    private var bottomLeftMetadata: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Заголовок аниме — кликабельный переход к тайтлу
            Button(action: onOpenAnime) {
                HStack(spacing: 8) {
                    Text(clip.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .shadow(color: .black.opacity(0.75), radius: 4)

                    HStack(spacing: 2) {
                        Text("Открыть")
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .glassEffect(.regular.tint(.white.opacity(0.2)).interactive(), in: .capsule)
                }
            }
            .buttonStyle(.plain)

            // Строка: Серия · Озвучка · Рейтинг · Год
            HStack(spacing: 6) {
                Text(clip.episodeLabel)
                if !clip.translationName.isEmpty {
                    Text("·")
                    Text(clip.translationName)
                        .lineLimit(1)
                }
                if let score = clip.score, score > 0 {
                    Text("·")
                    HStack(spacing: 2) {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                        Text(String(format: "%.1f", score))
                    }
                }
                if let year = clip.year, year > 0 {
                    Text("·")
                    Text(String(year))
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .shadow(color: .black.opacity(0.75), radius: 3)

            // Жанры + статус Онгоинг + окно отрывка
            HStack(spacing: 6) {
                if clip.status == "ongoing" {
                    Text("Онгоинг")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.green.opacity(0.72)))
                }

                ForEach(clip.genres.prefix(shouldCropToVertical ? 2 : 3), id: \.self) { genre in
                    Text(genre)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.white.opacity(0.18)))
                }

                Text("\(formatMMSS(slot.effectiveStartSec))–\(formatMMSS(slot.effectiveEndSec))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    private var shortsScrubber: some View {
        VStack(spacing: 4) {
            if isScrubbing {
                Text("\(formatMMSS(displayFraction * slot.clipDuration)) / \(formatMMSS(slot.clipDuration))")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.65)))
            }

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let height: CGFloat = isScrubbing ? 6 : 3
                let filled = max(height, width * displayFraction)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.3))
                        .frame(height: height)
                    Capsule()
                        .fill(themeManager.colors.accent)
                        .frame(width: min(width, filled), height: height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            isScrubbing = true
                            scrubFraction = max(0, min(1, val.location.x / width))
                        }
                        .onEnded { val in
                            let target = max(0, min(1, val.location.x / width))
                            slot.seekRelative(fraction: target)
                            isScrubbing = false
                        }
                )
            }
            .frame(height: 18)
        }
    }

    private func flashCenterBadge(symbol: String, color: Color) {
        centerBadgeTask?.cancel()
        centerBadgeSymbol = symbol
        centerBadgeColor = color
        withAnimation(.spring(response: 0.25, dampingFraction: 0.72)) {
            showCenterBadge = true
        }
        centerBadgeTask = Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                showCenterBadge = false
            }
        }
    }

    private func formatMMSS(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

#if os(iOS)
private struct ShortsScrollViewConfigurator: UIViewRepresentable {
    let activeIndex: Int
    let pageHeight: CGFloat
    let resnapToken: Int

    func makeUIView(context: Context) -> ShortsScrollConfiguratorView {
        let view = ShortsScrollConfiguratorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ShortsScrollConfiguratorView, context: Context) {
        let shouldResnap = uiView.lastResnapToken != resnapToken
        uiView.activeIndex = activeIndex
        uiView.pageHeight = pageHeight
        uiView.lastResnapToken = resnapToken
        uiView.configureAncestorScrollView(resnap: shouldResnap)
    }
}

private final class ShortsScrollConfiguratorView: UIView {
    var activeIndex: Int = 0
    var pageHeight: CGFloat = 0
    var lastResnapToken: Int = -1

    override func didMoveToWindow() {
        super.didMoveToWindow()
        configureAncestorScrollView(resnap: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        configureAncestorScrollView(resnap: false)
    }

    private func findScrollView() -> UIScrollView? {
        var current = superview
        while let view = current {
            if let sv = view as? UIScrollView {
                return sv
            }
            current = view.superview
        }
        return nil
    }

    func configureAncestorScrollView(resnap: Bool) {
        guard let scrollView = findScrollView() else { return }
        if scrollView.contentInsetAdjustmentBehavior != .never {
            scrollView.contentInsetAdjustmentBehavior = .never
        }
        if scrollView.contentInset != .zero {
            scrollView.contentInset = .zero
        }
        if scrollView.verticalScrollIndicatorInsets != .zero {
            scrollView.verticalScrollIndicatorInsets = .zero
        }
        guard resnap else { return }
        let targetIndex = activeIndex
        let targetPageHeight = pageHeight
        Task { @MainActor [weak scrollView] in
            guard let scrollView else { return }
            if scrollView.contentInsetAdjustmentBehavior != .never {
                scrollView.contentInsetAdjustmentBehavior = .never
            }
            if scrollView.contentInset != .zero {
                scrollView.contentInset = .zero
            }
            guard scrollView.bounds.height > 0,
                  targetPageHeight > 0,
                  !scrollView.isDragging,
                  !scrollView.isDecelerating else {
                return
            }
            let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            let rawTargetY = CGFloat(max(0, targetIndex)) * targetPageHeight
            let targetY = min(maxY, max(0, rawTargetY))
            if abs(scrollView.contentOffset.y - targetY) > 1.0 {
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: false)
            }
        }
    }
}
#endif
