import Combine
import Foundation
import SwiftUI

@MainActor
final class ShortsFeedViewModel: ObservableObject {
    @Published var clips: [ShortsClipDTO] = []
    @Published var activeClipId: String?
    @Published private(set) var isInitialLoading: Bool = false
    @Published private(set) var isLoadingMore: Bool = false
    @Published private(set) var isAcceleratedMode: Bool = false
    @Published private(set) var isPrewarmedOnly: Bool = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var topicMetaBySid: [String: ShikimoriTopicMetaDTO] = [:]

    let playerPool = ShortsPlayerPool()
    let scopedAnime: AnimeItem?
    let scopedTranslation: TranslationOptionDTO?

    private let targetBufferAhead: Int = 4
    private let highQuality: Int = 720
    private let fastQuality: Int = 360

    private var sessionId: Int?
    private var isStarting: Bool = false
    private var isAllowedToPlay: Bool = true
    private var autoAdvance: Bool = true
    private var loadGeneration: Int = 0
    private var refillTask: Task<Void, Never>?
    private var fetchedTopicMetaSids: Set<String> = []
    private var feedbackSentForClip: Set<String> = []

    init(scopedAnime: AnimeItem? = nil, scopedTranslation: TranslationOptionDTO? = nil) {
        self.scopedAnime = scopedAnime
        self.scopedTranslation = scopedTranslation
        playerPool.onClipEnded = { [weak self] clipId in
            self?.handleClipEnded(clipId: clipId)
        }
        playerPool.onInvalidShort = { [weak self] clipId in
            self?.handleInvalidShort(clipId: clipId)
        }
        playerPool.onSlotDeactivated = { [weak self] clipId, watched, duration in
            self?.handleImplicitWatchFeedback(clipId: clipId, watched: watched, duration: duration)
        }
        playerPool.onSlotReady = { [weak self] clipId in
            self?.handleSlotReady(clipId: clipId)
        }
    }

    var activeIndex: Int? {
        guard let activeClipId else { return nil }
        return clips.firstIndex(where: { $0.clipId == activeClipId })
    }

    var activeClip: ShortsClipDTO? {
        guard let idx = activeIndex else { return nil }
        return clips[idx]
    }

    var remainingAhead: Int {
        guard !clips.isEmpty, let idx = activeIndex else { return 0 }
        return max(0, clips.count - 1 - idx)
    }

    /// Ускоренный режим включается, когда лента пуста либо проигрывается
    /// последний / предпоследний предзагруженный клип (`remainingAhead <= 1`).
    var isLowBufferRush: Bool {
        clips.isEmpty || remainingAhead <= 1
    }

    var canGoPrevious: Bool {
        guard let idx = activeIndex else { return false }
        return idx > 0
    }

    var canGoNext: Bool {
        guard let idx = activeIndex else { return false }
        return idx + 1 < clips.count
    }

    var hasActiveOrLoadedClips: Bool {
        sessionId != nil || isStarting || !clips.isEmpty
    }

    func configure(autoAdvance: Bool, allowedToPlay: Bool) {
        self.autoAdvance = autoAdvance
        self.isAllowedToPlay = allowedToPlay
        if allowedToPlay {
            syncPlayerWindowAndUpgrades()
        } else {
            playerPool.pauseForBackground()
        }
    }

    func startIfNeeded() {
        guard sessionId == nil, !isStarting else { return }
        restartFeed()
    }

    func restartFeed() {
        loadGeneration &+= 1
        let gen = loadGeneration
        refillTask?.cancel()
        refillTask = nil

        isStarting = true
        isInitialLoading = true
        isLoadingMore = false
        isAcceleratedMode = true
        isPrewarmedOnly = false
        errorMessage = nil

        let oldSession = sessionId
        sessionId = nil
        playerPool.teardownAll()
        clips = []
        activeClipId = nil
        topicMetaBySid.removeAll()
        fetchedTopicMetaSids.removeAll()
        feedbackSentForClip.removeAll()

        Task {
            if let oldSession {
                await PythonBridge.shared.closeShortsSession(sessionId: oldSession)
            }
            do {
                let initDTO = try await PythonBridge.shared.createShortsSession(
                    preferredQuality: highQuality,
                    rawItemJson: scopedAnime?.rawItemJson,
                    translationRawJson: scopedTranslation?.rawJson
                )
                guard gen == self.loadGeneration else {
                    await PythonBridge.shared.closeShortsSession(sessionId: initDTO.sessionId)
                    return
                }
                self.sessionId = initDTO.sessionId

                // Стартуем потоково: сразу запрашиваем 1-й клип в ускоренном качестве
                let firstBatch = try await PythonBridge.shared.nextShortsBatch(
                    sessionId: initDTO.sessionId,
                    count: 1,
                    preferredQuality: fastQuality
                )
                guard gen == self.loadGeneration else { return }
                self.isStarting = false
                self.isInitialLoading = false

                guard let first = firstBatch.first else {
                    self.errorMessage = "Не удалось подобрать клипы. Попробуйте обновить ленту."
                    return
                }

                self.clips = [first]
                self.activeClipId = first.clipId
                self.syncPlayerWindowAndUpgrades()
                self.prefetchTopicMetaAround(index: 0)
                // Сразу добираем оставшийся буфер по одному в фоне
                self.ensureBufferFilled()
            } catch {
                guard gen == self.loadGeneration else { return }
                self.isStarting = false
                self.isInitialLoading = false
                self.errorMessage = "Не удалось загрузить клипы: \(error.localizedDescription)"
            }
        }
    }

    func clearLoadedClips() {
        loadGeneration &+= 1
        refillTask?.cancel()
        refillTask = nil

        isStarting = false
        isInitialLoading = false
        isLoadingMore = false
        isAcceleratedMode = false
        isPrewarmedOnly = false
        errorMessage = nil

        let oldSession = sessionId
        sessionId = nil
        playerPool.teardownAll()
        clips = []
        activeClipId = nil
        topicMetaBySid.removeAll()
        fetchedTopicMetaSids.removeAll()
        feedbackSentForClip.removeAll()

        if let oldSession {
            Task {
                await PythonBridge.shared.closeShortsSession(sessionId: oldSession)
            }
        }
    }

    func markEnteredByUser() {
        guard isPrewarmedOnly else { return }
        isPrewarmedOnly = false
        if let idx = activeIndex {
            prefetchTopicMetaAround(index: idx)
        }
        ensureBufferFilled()
    }

    func prewarmFirstClipSilently() async {
        guard scopedAnime == nil, sessionId == nil, !isStarting, clips.isEmpty else { return }
        let gen = loadGeneration
        isStarting = true
        isPrewarmedOnly = true
        errorMessage = nil

        do {
            let initDTO = try await PythonBridge.shared.createShortsSession(
                preferredQuality: highQuality
            )
            guard gen == self.loadGeneration else {
                await PythonBridge.shared.closeShortsSession(sessionId: initDTO.sessionId)
                return
            }

            let firstBatch = try await PythonBridge.shared.nextShortsBatch(
                sessionId: initDTO.sessionId,
                count: 1,
                preferredQuality: highQuality
            )
            guard gen == self.loadGeneration else {
                await PythonBridge.shared.closeShortsSession(sessionId: initDTO.sessionId)
                return
            }

            guard let first = firstBatch.first else {
                self.isStarting = false
                self.isPrewarmedOnly = false
                await PythonBridge.shared.closeShortsSession(sessionId: initDTO.sessionId)
                return
            }

            self.sessionId = initDTO.sessionId
            self.clips = [first]
            self.activeClipId = first.clipId
            self.isStarting = false
            self.isInitialLoading = false
            self.syncPlayerWindowAndUpgrades()

            if !self.isPrewarmedOnly {
                self.prefetchTopicMetaAround(index: 0)
                self.ensureBufferFilled()
            }
        } catch {
            guard gen == self.loadGeneration else { return }
            self.isStarting = false
            self.isPrewarmedOnly = false
        }
    }

    func handleActiveClipChanged(to newClipId: String?) {
        guard let newClipId,
              let idx = clips.firstIndex(where: { $0.clipId == newClipId }) else { return }

        syncPlayerWindowAndUpgrades()
        prefetchTopicMetaAround(index: idx)
        ensureBufferFilled()
    }

    private func handleSlotReady(clipId: String) {
        guard activeClipId == clipId, !isLowBufferRush, let idx = activeIndex else { return }
        playerPool.upgradeUpcomingSlotsIfNeeded(
            clips: clips,
            activeIndex: idx,
            targetQuality: highQuality
        )
    }

    private func syncPlayerWindowAndUpgrades() {
        let rush = isLowBufferRush
        isAcceleratedMode = rush
        guard let idx = activeIndex else { return }
        playerPool.updateWindow(
            clips: clips,
            activeIndex: idx,
            allowedToPlay: isAllowedToPlay,
            isLowBufferRush: rush,
            preferredQuality: highQuality
        )
    }

    /// Потоковый конвейер: забирает строго по 1 клипу до достижения `targetBufferAhead`.
    /// Пока `remainingAhead <= 1` — ускоренный режим (`360p`), далее — снова `720p` + фоновый апгрейд.
    func ensureBufferFilled() {
        guard sessionId != nil, !isInitialLoading else { return }
        if let existing = refillTask, !existing.isCancelled {
            return
        }
        let gen = loadGeneration
        isLoadingMore = true

        refillTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    self.refillTask = nil
                    self.isLoadingMore = false
                    self.isAcceleratedMode = self.isLowBufferRush
                    self.syncPlayerWindowAndUpgrades()
                }
            }

            while !Task.isCancelled {
                guard let self, gen == self.loadGeneration, let sid = self.sessionId else {
                    break
                }
                let ahead = self.remainingAhead
                if ahead >= self.targetBufferAhead {
                    break
                }

                let rush = (ahead <= 1)
                self.isAcceleratedMode = rush
                let reqQuality = rush ? self.fastQuality : self.highQuality

                do {
                    let batch = try await PythonBridge.shared.nextShortsBatch(
                        sessionId: sid,
                        count: 1,
                        preferredQuality: reqQuality
                    )
                    guard !Task.isCancelled, gen == self.loadGeneration else { break }
                    guard let nextClip = batch.first else { break }

                    if !self.clips.contains(where: { $0.clipId == nextClip.clipId }) {
                        self.clips.append(nextClip)
                        if self.activeClipId == nil {
                            self.activeClipId = nextClip.clipId
                        }
                        self.syncPlayerWindowAndUpgrades()
                    }
                } catch {
                    break
                }
            }
        }
    }

    func goNext() {
        guard let idx = activeIndex else { return }
        let nextIdx = idx + 1
        if nextIdx < clips.count {
            withAnimation(.easeInOut(duration: 0.28)) {
                activeClipId = clips[nextIdx].clipId
            }
        } else {
            ensureBufferFilled()
        }
    }

    func goPrevious() {
        guard let idx = activeIndex, idx > 0 else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            activeClipId = clips[idx - 1].clipId
        }
    }

    func handleClipEnded(clipId: String) {
        guard activeClipId == clipId else { return }
        if autoAdvance {
            if canGoNext {
                goNext()
            } else {
                ensureBufferFilled()
                playerPool.slots[clipId]?.restartClip(autoPlay: true)
            }
        } else {
            playerPool.slots[clipId]?.restartClip(autoPlay: true)
        }
    }

    func handleInvalidShort(clipId: String) {
        guard let idx = clips.firstIndex(where: { $0.clipId == clipId }) else { return }
        let wasActive = (activeClipId == clipId)
        clips.remove(at: idx)
        if wasActive {
            if idx < clips.count {
                activeClipId = clips[idx].clipId
            } else if let last = clips.last {
                activeClipId = last.clipId
            } else {
                activeClipId = nil
            }
        }
        syncPlayerWindowAndUpgrades()
        ensureBufferFilled()
    }

    func toggleLike(for clipId: String) {
        guard let idx = clips.firstIndex(where: { $0.clipId == clipId }) else { return }
        let current = clips[idx].reaction
        let event = (current == "like") ? "unlike" : "like"
        let optimistic: String? = (current == "like") ? nil : "like"
        clips[idx].reaction = optimistic
        sendReaction(clipId: clipId, event: event, refillTail: event == "like")
    }

    func setLike(for clipId: String) {
        guard let idx = clips.firstIndex(where: { $0.clipId == clipId }) else { return }
        guard clips[idx].reaction != "like" else { return }
        clips[idx].reaction = "like"
        sendReaction(clipId: clipId, event: "like", refillTail: true)
    }

    func toggleDislike(for clipId: String) {
        guard let idx = clips.firstIndex(where: { $0.clipId == clipId }) else { return }
        let current = clips[idx].reaction
        let event = (current == "dislike") ? "undislike" : "dislike"
        let optimistic: String? = (current == "dislike") ? nil : "dislike"
        clips[idx].reaction = optimistic
        // По решению пользователя: при дизлайке остаёмся на текущем ролике, но обновляем хвост очереди
        sendReaction(clipId: clipId, event: event, refillTail: event == "dislike")
    }

    private func sendReaction(clipId: String, event: String, refillTail: Bool) {
        guard let sessionId else { return }
        let gen = loadGeneration
        Task {
            let result = try? await PythonBridge.shared.recordShortsFeedback(
                sessionId: sessionId,
                clipId: clipId,
                event: event
            )
            guard gen == self.loadGeneration else { return }
            if let result, result.ok,
               let idx = self.clips.firstIndex(where: { $0.clipId == clipId }) {
                self.clips[idx].reaction = result.reaction
            }
            if refillTail, scopedAnime == nil, let actIdx = self.activeIndex {
                self.refillTask?.cancel()
                self.refillTask = nil
                let keepUntil = min(self.clips.count, actIdx + 2)
                if keepUntil < self.clips.count {
                    self.clips.removeSubrange(keepUntil..<self.clips.count)
                }
                self.syncPlayerWindowAndUpgrades()
                self.ensureBufferFilled()
            }
        }
    }

    func recordOpenAnime(for clip: ShortsClipDTO) {
        playerPool.pauseActive()
        guard let sessionId else { return }
        Task {
            _ = try? await PythonBridge.shared.recordShortsFeedback(
                sessionId: sessionId,
                clipId: clip.clipId,
                event: "open_anime"
            )
        }
    }

    private func handleImplicitWatchFeedback(clipId: String, watched: Double, duration: Double) {
        guard let sessionId, !feedbackSentForClip.contains(clipId) else { return }
        let event: String?
        if duration > 0 && watched >= duration * 0.6 {
            event = "watch_complete"
        } else if watched > 0.4 && watched < 5.0 {
            event = "quick_skip"
        } else {
            event = nil
        }
        guard let event else { return }
        feedbackSentForClip.insert(clipId)
        Task {
            _ = try? await PythonBridge.shared.recordShortsFeedback(
                sessionId: sessionId,
                clipId: clipId,
                event: event,
                watchSeconds: watched,
                clipDuration: duration
            )
        }
    }

    func updateTopicCommentsCount(shikimoriId: String, count: Int) {
        let existing = topicMetaBySid[shikimoriId]
        topicMetaBySid[shikimoriId] = ShikimoriTopicMetaDTO(
            topicId: existing?.topicId,
            commentsCount: count
        )
    }

    private func prefetchTopicMetaAround(index: Int) {
        let upper = min(clips.count - 1, index + 1)
        guard index >= 0, index <= upper else { return }
        for i in index...upper {
            let clip = clips[i]
            let sid = clip.shikimoriId
            guard !sid.isEmpty, !fetchedTopicMetaSids.contains(sid) else { continue }
            fetchedTopicMetaSids.insert(sid)
            let url = clip.shikimoriUrl
            Task {
                if let meta = try? await PythonBridge.shared.loadShikimoriTopicMeta(
                    shikimoriId: sid,
                    shikimoriUrl: url
                ) {
                    self.topicMetaBySid[sid] = meta
                }
            }
        }
    }

    func shutdown() {
        refillTask?.cancel()
        refillTask = nil
        playerPool.teardownAll()
        if let sid = sessionId {
            sessionId = nil
            Task {
                await PythonBridge.shared.closeShortsSession(sessionId: sid)
            }
        }
    }
}
