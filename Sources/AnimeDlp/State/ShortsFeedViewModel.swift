import Combine
import Foundation
import SwiftUI

@MainActor
final class ShortsFeedViewModel: ObservableObject {
    @Published var clips: [ShortsClipDTO] = []
    @Published var activeClipId: String?
    @Published private(set) var isInitialLoading: Bool = false
    @Published private(set) var isLoadingMore: Bool = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var topicMetaBySid: [String: ShikimoriTopicMetaDTO] = [:]

    let playerPool = ShortsPlayerPool()

    private var sessionId: Int?
    private var isStarting: Bool = false
    private var isAllowedToPlay: Bool = true
    private var autoAdvance: Bool = true
    private var preferredQuality: Int = 720
    private var loadGeneration: Int = 0
    private var fetchedTopicMetaSids: Set<String> = []
    private var feedbackSentForClip: Set<String> = []

    init() {
        playerPool.onClipEnded = { [weak self] clipId in
            self?.handleClipEnded(clipId: clipId)
        }
        playerPool.onInvalidShort = { [weak self] clipId in
            self?.handleInvalidShort(clipId: clipId)
        }
        playerPool.onSlotDeactivated = { [weak self] clipId, watched, duration in
            self?.handleImplicitWatchFeedback(clipId: clipId, watched: watched, duration: duration)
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

    var canGoPrevious: Bool {
        guard let idx = activeIndex else { return false }
        return idx > 0
    }

    var canGoNext: Bool {
        guard let idx = activeIndex else { return false }
        return idx + 1 < clips.count
    }

    func configure(autoAdvance: Bool, allowedToPlay: Bool) {
        self.autoAdvance = autoAdvance
        self.isAllowedToPlay = allowedToPlay
        if allowedToPlay {
            if let idx = activeIndex {
                playerPool.updateWindow(clips: clips, activeIndex: idx, allowedToPlay: true)
            }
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
        isStarting = true
        isInitialLoading = true
        isLoadingMore = false
        errorMessage = nil

        let oldSession = sessionId
        sessionId = nil
        playerPool.teardownAll()
        clips = []
        activeClipId = nil
        feedbackSentForClip.removeAll()

        Task {
            if let oldSession {
                await PythonBridge.shared.closeShortsSession(sessionId: oldSession)
            }
            do {
                let initDTO = try await PythonBridge.shared.createShortsSession(
                    preferredQuality: preferredQuality
                )
                guard gen == self.loadGeneration else {
                    await PythonBridge.shared.closeShortsSession(sessionId: initDTO.sessionId)
                    return
                }
                self.sessionId = initDTO.sessionId
                let firstBatch = try await PythonBridge.shared.nextShortsBatch(
                    sessionId: initDTO.sessionId,
                    count: 4
                )
                guard gen == self.loadGeneration else { return }
                self.isStarting = false
                self.isInitialLoading = false
                if firstBatch.isEmpty {
                    self.errorMessage = "Не удалось подобрать клипы. Попробуйте обновить ленту."
                    return
                }
                self.clips = firstBatch
                self.activeClipId = firstBatch.first?.clipId
                self.playerPool.updateWindow(
                    clips: self.clips,
                    activeIndex: 0,
                    allowedToPlay: self.isAllowedToPlay
                )
                self.prefetchTopicMetaAround(index: 0)
            } catch {
                guard gen == self.loadGeneration else { return }
                self.isStarting = false
                self.isInitialLoading = false
                self.errorMessage = "Не удалось загрузить клипы: \(error.localizedDescription)"
            }
        }
    }

    func handleActiveClipChanged(to newClipId: String?) {
        guard let newClipId,
              let idx = clips.firstIndex(where: { $0.clipId == newClipId }) else { return }

        playerPool.updateWindow(
            clips: clips,
            activeIndex: idx,
            allowedToPlay: isAllowedToPlay
        )
        prefetchTopicMetaAround(index: idx)

        let remaining = clips.count - 1 - idx
        if remaining <= 3 {
            loadMoreIfNeeded()
        }
    }

    func loadMoreIfNeeded(minCount: Int = 3) {
        guard let sessionId, !isLoadingMore, !isInitialLoading else { return }
        let gen = loadGeneration
        isLoadingMore = true
        Task {
            do {
                let batch = try await PythonBridge.shared.nextShortsBatch(
                    sessionId: sessionId,
                    count: minCount
                )
                guard gen == self.loadGeneration else { return }
                let existingIds = Set(self.clips.map(\.clipId))
                let uniqueNew = batch.filter { !existingIds.contains($0.clipId) }
                if !uniqueNew.isEmpty {
                    self.clips.append(contentsOf: uniqueNew)
                    if let idx = self.activeIndex {
                        self.playerPool.updateWindow(
                            clips: self.clips,
                            activeIndex: idx,
                            allowedToPlay: self.isAllowedToPlay
                        )
                    }
                }
                self.isLoadingMore = false
            } catch {
                guard gen == self.loadGeneration else { return }
                self.isLoadingMore = false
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
            loadMoreIfNeeded(minCount: 3)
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
                loadMoreIfNeeded(minCount: 3)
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
                loadMoreIfNeeded(minCount: 3)
            }
        }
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
            if refillTail, let actIdx = self.activeIndex {
                let keepUntil = min(self.clips.count, actIdx + 2)
                if keepUntil < self.clips.count {
                    self.clips.removeSubrange(keepUntil..<self.clips.count)
                }
                self.loadMoreIfNeeded(minCount: 4)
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
        playerPool.teardownAll()
        if let sid = sessionId {
            sessionId = nil
            Task {
                await PythonBridge.shared.closeShortsSession(sessionId: sid)
            }
        }
    }
}
