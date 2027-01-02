import AVFoundation
import Combine
import Foundation

private let kEdgeMarginSeconds: Double = 180.0
private let kMinClipSeconds: Double = 60.0
private let kMaxClipSeconds: Double = 180.0
private let kMinValidEpisodeSeconds: Double = 420.0

@MainActor
final class ShortsPlayerSlot: ObservableObject, Identifiable {
    let id: String
    let clip: ShortsClipDTO
    let player = AVPlayer()

    @Published private(set) var isReady: Bool = false
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = true
    @Published private(set) var errorMessage: String?
    @Published private(set) var isInvalidShort: Bool = false
    @Published private(set) var effectiveStartSec: Double
    @Published private(set) var effectiveEndSec: Double
    @Published private(set) var relativePosition: Double = 0.0
    @Published private(set) var activeQuality: Int
    @Published private(set) var hasBeenPlayed: Bool = false
    @Published private(set) var userLockedQuality: Bool = false

    var clipDuration: Double {
        max(1.0, effectiveEndSec - effectiveStartSec)
    }

    var onReachedClipEnd: ((String) -> Void)?
    var onInvalidShort: ((String) -> Void)?
    var onBecameReady: ((String) -> Void)?

    private var wantPlaying: Bool = false
    private var didPrepare: Bool = false
    private var didAttemptHLSFallback: Bool = false
    private var isSeeking: Bool = false
    private var isUpgradingQuality: Bool = false
    private var loadGeneration: Int = 0
    private var watchedAccumulated: Double = 0.0
    private var lastTickWallTime: Date?
    private var endFiredForCurrentPass: Bool = false

    private var itemStatusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var timeObserverToken: Any?
    private var prepareTask: Task<Void, Never>?
    private var shadowUpgradeTask: Task<Void, Never>?
    private var shadowStatusObs: NSKeyValueObservation?
    private var shadowItem: AVPlayerItem?

    init(clip: ShortsClipDTO) {
        self.id = clip.clipId
        self.clip = clip
        self.effectiveStartSec = Double(clip.startSec)
        self.effectiveEndSec = Double(clip.endSec)
        self.activeQuality = clip.pickedQuality

        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        player.volume = 1.0

        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] pl, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let playingNow = (pl.timeControlStatus == .playing)
                self.isPlaying = playingNow
                if pl.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    self.isBuffering = true
                } else if playingNow || pl.timeControlStatus == .paused {
                    if self.isReady && !self.isSeeking {
                        self.isBuffering = false
                    }
                }
                if playingNow {
                    self.lastTickWallTime = Date()
                } else {
                    self.flushWatchTime()
                }
            }
        }

        let interval = CMTime(seconds: 0.15, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.onPeriodicTick(time: time)
            }
        }
    }

    func watchedStats() -> (watchedSeconds: Double, clipDuration: Double) {
        flushWatchTime()
        return (watchedAccumulated, clipDuration)
    }

    func resetWatchStats() {
        watchedAccumulated = 0.0
        lastTickWallTime = isPlaying ? Date() : nil
    }

    private func flushWatchTime() {
        guard let last = lastTickWallTime else { return }
        let dt = Date().timeIntervalSince(last)
        if dt > 0 && dt < 5.0 {
            watchedAccumulated += dt
        }
        lastTickWallTime = nil
    }

    func prepare(
        isMuted: Bool,
        targetQuality: Int? = nil,
        fastMode: Bool = false,
        forceURLString: String? = nil,
        isHLSFallback: Bool = false
    ) {
        if didPrepare && forceURLString == nil {
            player.isMuted = isMuted
            return
        }
        if !didPrepare && forceURLString == nil && !userLockedQuality, let targetQuality {
            activeQuality = clip.bestQuality(upTo: targetQuality)
        }
        didPrepare = true
        player.isMuted = isMuted
        if !isHLSFallback {
            didAttemptHLSFallback = false
        }

        cancelBackgroundUpgrade()
        loadGeneration &+= 1
        let gen = loadGeneration
        prepareTask?.cancel()
        itemStatusObs?.invalidate()
        itemStatusObs = nil

        errorMessage = nil
        isReady = false
        isBuffering = true
        endFiredForCurrentPass = false

        let urlStr: String
        if let forceURLString {
            urlStr = forceURLString
        } else {
            urlStr = clip.streamUrls[String(activeQuality)] ?? clip.streamUrl
        }
        guard let url = URL(string: urlStr) else {
            isBuffering = false
            errorMessage = "Некорректный URL потока"
            return
        }

        let headers = PythonBridge.shared.metadata?.headers ?? [:]
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])

        prepareTask = Task { @MainActor [weak self] in
            guard let self, gen == self.loadGeneration else { return }

            // Проверяем реальную длительность серии, чтобы строго соблюсти правило ±3 минут
            if let cmDur = try? await asset.load(.duration) {
                guard gen == self.loadGeneration else { return }
                let realDur = cmDur.seconds
                if realDur.isFinite && realDur > 0 {
                    if realDur < kMinValidEpisodeSeconds {
                        self.isInvalidShort = true
                        self.isBuffering = false
                        self.onInvalidShort?(self.id)
                        return
                    }
                    self.clampWindow(toRealDuration: realDur)
                }
            }

            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = fastMode ? 6.0 : 15.0

            self.itemStatusObs = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    switch observed.status {
                    case .readyToPlay:
                        self.seekToStartForPreload(gen: gen)
                    case .failed:
                        let fallbackHLS = self.clip.hlsUrls[String(self.activeQuality)] ?? self.clip.hlsUrl
                        if !self.didAttemptHLSFallback && !fallbackHLS.isEmpty && urlStr != fallbackHLS {
                            self.didAttemptHLSFallback = true
                            self.didPrepare = false
                            self.prepare(
                                isMuted: self.player.isMuted,
                                fastMode: fastMode,
                                forceURLString: fallbackHLS,
                                isHLSFallback: true
                            )
                        } else {
                            self.isBuffering = false
                            self.errorMessage = observed.error?.localizedDescription ?? "Не удалось загрузить видео"
                        }
                    case .unknown:
                        break
                    @unknown default:
                        break
                    }
                }
            }

            self.player.replaceCurrentItem(with: item)
        }
    }

    /// Фоновый апгрейд качества для уже предзагруженного, но ещё не проигранного клипа.
    /// Использует `asset.load(.isPlayable, .duration, .tracks)` чтобы гарантированно
    /// подготовить ресурс без привязки к активному `AVPlayer` и не трогать рабочий `360p` поток при сбое.
    func upgradeQualityInBackground(to targetQuality: Int) {
        guard !hasBeenPlayed,
              !userLockedQuality,
              !wantPlaying,
              !isUpgradingQuality,
              errorMessage == nil else {
            return
        }

        let resolvedQ = clip.bestQuality(upTo: targetQuality)
        guard resolvedQ > activeQuality else { return }

        // Если слот ещё не был догружен в низком качестве — просто перезапускаем подготовку в высоком.
        if !isReady {
            didPrepare = false
            didAttemptHLSFallback = false
            prepare(isMuted: player.isMuted, targetQuality: resolvedQ, fastMode: false)
            return
        }

        guard let urlStr = clip.streamUrls[String(resolvedQ)] ?? clip.hlsUrls[String(resolvedQ)],
              let url = URL(string: urlStr) else {
            return
        }

        isUpgradingQuality = true
        let gen = loadGeneration
        let headers = PythonBridge.shared.metadata?.headers ?? [:]
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])

        shadowUpgradeTask?.cancel()
        shadowUpgradeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (playable, cmDur, _) = try await asset.load(.isPlayable, .duration, .tracks)
                guard !Task.isCancelled,
                      gen == self.loadGeneration,
                      playable,
                      !self.hasBeenPlayed,
                      !self.wantPlaying,
                      !self.userLockedQuality else {
                    self.isUpgradingQuality = false
                    return
                }

                let realDur = cmDur.seconds
                if realDur.isFinite && realDur > 0 && realDur < kMinValidEpisodeSeconds {
                    self.isUpgradingQuality = false
                    return
                }

                let candidate = AVPlayerItem(asset: asset)
                candidate.preferredForwardBufferDuration = 15.0
                self.shadowItem = candidate

                self.shadowStatusObs?.invalidate()
                self.shadowStatusObs = candidate.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
                    Task { @MainActor [weak self] in
                        guard let self, gen == self.loadGeneration, self.shadowItem === observed else { return }
                        if observed.status == .failed {
                            self.cancelBackgroundUpgrade()
                        }
                    }
                }

                // Подменяем только пока слот не проигрывается пользователем
                self.itemStatusObs?.invalidate()
                self.itemStatusObs = nil
                self.activeQuality = resolvedQ
                if realDur.isFinite && realDur > 0 {
                    self.clampWindow(toRealDuration: realDur)
                }

                let target = CMTime(seconds: self.effectiveStartSec, preferredTimescale: 600)
                let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
                self.player.replaceCurrentItem(with: candidate)
                self.shadowStatusObs?.invalidate()
                self.shadowStatusObs = nil
                self.shadowItem = nil

                self.itemStatusObs = candidate.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
                    Task { @MainActor [weak self] in
                        guard let self, gen == self.loadGeneration else { return }
                        switch observed.status {
                        case .readyToPlay:
                            self.isSeeking = true
                            self.player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
                                Task { @MainActor [weak self] in
                                    guard let self, gen == self.loadGeneration else { return }
                                    self.isSeeking = false
                                    self.isUpgradingQuality = false
                                    self.isReady = true
                                    self.isBuffering = false
                                    self.relativePosition = 0.0
                                    if self.wantPlaying {
                                        self.player.play()
                                    }
                                }
                            }
                        case .failed:
                            let fallbackLow = self.clip.lowestQuality
                            self.isUpgradingQuality = false
                            if fallbackLow < resolvedQ {
                                self.activeQuality = fallbackLow
                                self.didPrepare = false
                                self.prepare(isMuted: self.player.isMuted, targetQuality: fallbackLow, fastMode: true)
                            }
                        case .unknown:
                            break
                        @unknown default:
                            break
                        }
                    }
                }
            } catch {
                self.cancelBackgroundUpgrade()
            }
        }
    }

    func cancelBackgroundUpgrade() {
        shadowUpgradeTask?.cancel()
        shadowUpgradeTask = nil
        shadowStatusObs?.invalidate()
        shadowStatusObs = nil
        shadowItem = nil
        isUpgradingQuality = false
    }

    private func clampWindow(toRealDuration realDur: Double) {
        let safeStart = kEdgeMarginSeconds
        let safeEnd = realDur - kEdgeMarginSeconds
        let available = safeEnd - safeStart
        guard available >= kMinClipSeconds else { return }

        var desiredLen = effectiveEndSec - effectiveStartSec
        desiredLen = max(kMinClipSeconds, min(min(kMaxClipSeconds, available), desiredLen))

        var start = effectiveStartSec
        if start < safeStart {
            start = safeStart
        }
        if start + desiredLen > safeEnd {
            start = max(safeStart, safeEnd - desiredLen)
        }
        effectiveStartSec = start
        effectiveEndSec = start + desiredLen
    }

    private func seekToStartForPreload(gen: Int) {
        guard !isReady, gen == loadGeneration else { return }
        isSeeking = true
        let target = CMTime(seconds: effectiveStartSec, preferredTimescale: 600)
        let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, gen == self.loadGeneration else { return }
                self.isSeeking = false
                self.isReady = true
                self.isBuffering = false
                self.relativePosition = 0.0
                self.onBecameReady?(self.id)
                if self.wantPlaying {
                    self.player.play()
                }
            }
        }
    }

    func activate(isMuted: Bool, targetQuality: Int? = nil, fastMode: Bool = false) {
        cancelBackgroundUpgrade()
        wantPlaying = true
        hasBeenPlayed = true
        player.isMuted = isMuted
        endFiredForCurrentPass = false
        if !didPrepare {
            prepare(isMuted: isMuted, targetQuality: targetQuality, fastMode: fastMode)
            return
        }
        if isReady {
            let cur = player.currentTime().seconds
            if !cur.isFinite || cur < effectiveStartSec - 1.0 || cur >= effectiveEndSec - 0.5 {
                restartClip(autoPlay: true)
            } else {
                isBuffering = false
                player.play()
            }
        }
    }

    func pause() {
        wantPlaying = false
        flushWatchTime()
        player.pause()
    }

    func togglePlayPause() {
        if errorMessage != nil {
            retry()
            return
        }
        if isPlaying || wantPlaying {
            pause()
        } else {
            wantPlaying = true
            hasBeenPlayed = true
            endFiredForCurrentPass = false
            if isReady {
                let cur = player.currentTime().seconds
                if cur.isFinite && cur >= effectiveEndSec - 0.5 {
                    restartClip(autoPlay: true)
                } else {
                    player.play()
                }
            }
        }
    }

    func restartClip(autoPlay: Bool = true) {
        endFiredForCurrentPass = false
        wantPlaying = autoPlay
        if autoPlay {
            hasBeenPlayed = true
        }
        relativePosition = 0.0
        guard player.currentItem != nil else {
            prepare(isMuted: player.isMuted)
            return
        }
        let target = CMTime(seconds: effectiveStartSec, preferredTimescale: 600)
        let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
        isSeeking = true
        let gen = loadGeneration
        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, gen == self.loadGeneration else { return }
                self.isSeeking = false
                if self.wantPlaying {
                    self.player.play()
                }
            }
        }
    }

    func seekRelative(fraction: Double) {
        guard player.currentItem != nil else { return }
        let clampedFrac = max(0.0, min(1.0, fraction))
        let offset = clampedFrac * clipDuration
        let targetSec = min(effectiveEndSec - 0.2, effectiveStartSec + offset)
        relativePosition = offset
        endFiredForCurrentPass = false
        isSeeking = true
        let gen = loadGeneration
        let target = CMTime(seconds: targetSec, preferredTimescale: 600)
        let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, gen == self.loadGeneration else { return }
                self.isSeeking = false
            }
        }
    }

    func switchQuality(_ quality: Int) {
        guard quality != activeQuality else { return }
        userLockedQuality = true
        cancelBackgroundUpgrade()
        activeQuality = quality
        let wasPlaying = wantPlaying
        didPrepare = false
        didAttemptHLSFallback = false
        let newURL = clip.streamUrls[String(quality)] ?? clip.hlsUrls[String(quality)] ?? clip.streamUrl
        prepare(isMuted: player.isMuted, targetQuality: quality, fastMode: false, forceURLString: newURL)
        wantPlaying = wasPlaying
    }

    func retry() {
        cancelBackgroundUpgrade()
        didPrepare = false
        didAttemptHLSFallback = false
        wantPlaying = true
        prepare(isMuted: player.isMuted)
    }

    func setMuted(_ muted: Bool) {
        player.isMuted = muted
    }

    private func onPeriodicTick(time: CMTime) {
        guard isReady, !isSeeking else { return }
        let secs = time.seconds
        guard secs.isFinite else { return }

        if isPlaying {
            let now = Date()
            if let last = lastTickWallTime {
                let dt = now.timeIntervalSince(last)
                if dt > 0 && dt < 2.0 {
                    watchedAccumulated += dt
                }
            }
            lastTickWallTime = now
        }

        let rel = max(0.0, min(clipDuration, secs - effectiveStartSec))
        relativePosition = rel

        if wantPlaying && secs >= effectiveEndSec - 0.15 && !endFiredForCurrentPass {
            endFiredForCurrentPass = true
            onReachedClipEnd?(id)
        }
    }

    func teardown() {
        cancelBackgroundUpgrade()
        loadGeneration &+= 1
        prepareTask?.cancel()
        prepareTask = nil
        itemStatusObs?.invalidate()
        itemStatusObs = nil
        timeControlObs?.invalidate()
        timeControlObs = nil
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

@MainActor
final class ShortsPlayerPool: ObservableObject {
    @Published private(set) var slots: [String: ShortsPlayerSlot] = [:]
    @Published var isMuted: Bool = false {
        didSet {
            for slot in slots.values {
                slot.setMuted(isMuted)
            }
        }
    }

    var onClipEnded: ((String) -> Void)?
    var onInvalidShort: ((String) -> Void)?
    var onSlotDeactivated: ((String, Double, Double) -> Void)?
    var onSlotReady: ((String) -> Void)?

    private var activeClipId: String?
    private var isAllowedToPlay: Bool = true

    func slot(for clip: ShortsClipDTO) -> ShortsPlayerSlot {
        if let existing = slots[clip.clipId] {
            return existing
        }
        let created = ShortsPlayerSlot(clip: clip)
        created.onReachedClipEnd = { [weak self] id in
            self?.onClipEnded?(id)
        }
        created.onInvalidShort = { [weak self] id in
            self?.onInvalidShort?(id)
        }
        created.onBecameReady = { [weak self] id in
            self?.onSlotReady?(id)
        }
        slots[clip.clipId] = created
        return created
    }

    func updateWindow(
        clips: [ShortsClipDTO],
        activeIndex: Int,
        allowedToPlay: Bool,
        isLowBufferRush: Bool,
        preferredQuality: Int
    ) {
        self.isAllowedToPlay = allowedToPlay
        guard activeIndex >= 0, activeIndex < clips.count else { return }

        let newActiveClip = clips[activeIndex]
        let newActiveId = newActiveClip.clipId

        // Останавливаем прошлый активный слот и собираем статистику просмотра
        if let oldId = activeClipId, oldId != newActiveId, let oldSlot = slots[oldId] {
            oldSlot.pause()
            let stats = oldSlot.watchedStats()
            oldSlot.resetWatchStats()
            onSlotDeactivated?(oldId, stats.watchedSeconds, stats.clipDuration)
        }
        activeClipId = newActiveId

        // Создаём/подготавливаем окно [active-1, active, active+1, active+2] (максимум 4 слота)
        let lower = max(0, activeIndex - 1)
        let upper = min(clips.count - 1, activeIndex + 2)
        var keepIds = Set<String>()

        for idx in lower...upper {
            let clip = clips[idx]
            keepIds.insert(clip.clipId)
            let s = slot(for: clip)
            let targetQ = isLowBufferRush ? clip.lowestQuality : preferredQuality

            if idx == activeIndex {
                s.prepare(isMuted: isMuted, targetQuality: targetQ, fastMode: isLowBufferRush)
                if allowedToPlay {
                    s.activate(isMuted: isMuted, targetQuality: targetQ, fastMode: isLowBufferRush)
                } else {
                    s.pause()
                }
            } else {
                s.pause()
                s.prepare(isMuted: isMuted, targetQuality: targetQ, fastMode: isLowBufferRush)
            }
        }

        // Если запас восстановился и активный клип готов — апгрейдим непроигранные будущие слоты до 720p
        if !isLowBufferRush, slots[newActiveId]?.isReady == true {
            upgradeUpcomingSlotsIfNeeded(
                clips: clips,
                activeIndex: activeIndex,
                targetQuality: preferredQuality
            )
        }

        // Выгружаем слоты за пределами окна ±2 для освобождения аппаратных декодеров
        for (id, s) in slots where !keepIds.contains(id) {
            s.teardown()
            slots.removeValue(forKey: id)
        }
    }

    func upgradeUpcomingSlotsIfNeeded(
        clips: [ShortsClipDTO],
        activeIndex: Int,
        targetQuality: Int
    ) {
        let startIdx = activeIndex + 1
        let upper = min(clips.count - 1, activeIndex + 2)
        guard startIdx <= upper else { return }

        for idx in startIdx...upper {
            let clip = clips[idx]
            guard let s = slots[clip.clipId],
                  !s.hasBeenPlayed,
                  !s.userLockedQuality,
                  s.activeQuality < clip.bestQuality(upTo: targetQuality) else {
                continue
            }
            s.upgradeQualityInBackground(to: targetQuality)
        }
    }

    func pauseForBackground() {
        isAllowedToPlay = false
        for s in slots.values {
            s.pause()
        }
    }

    func resumeIfAllowed() {
        isAllowedToPlay = true
        if let id = activeClipId, let s = slots[id] {
            s.activate(isMuted: isMuted)
        }
    }

    func pauseActive() {
        if let id = activeClipId, let s = slots[id] {
            s.pause()
        }
    }

    func toggleMute() {
        isMuted.toggle()
    }

    func teardownAll() {
        for s in slots.values {
            s.teardown()
        }
        slots.removeAll()
        activeClipId = nil
    }
}
