#if os(macOS)
import AppKit
import AVKit
import SwiftUI

final class InteractiveAVPlayerView: AVPlayerView {
    weak var session: PlayerSession?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            Task { @MainActor [weak self] in
                self?.session?.toggleFullscreen()
            }
            return
        }
        super.mouseDown(with: event)
    }
}

/// Container NSView keeping AVPlayerView's internal subview hierarchy 100% untouched
/// while positioning compact, native NSHostingViews strictly over their own bounds
/// (centered status/error card + bottom-right "Пропустить заставку" button).
final class PlayerContainerNSView: NSView {
    let playerView: InteractiveAVPlayerView
    let statusHostingView: NSView
    let skipHostingView: NSView

    init(
        playerView: InteractiveAVPlayerView,
        statusHostingView: NSView,
        skipHostingView: NSView
    ) {
        self.playerView = playerView
        self.statusHostingView = statusHostingView
        self.skipHostingView = skipHostingView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        playerView.translatesAutoresizingMaskIntoConstraints = true
        playerView.autoresizingMask = [.width, .height]
        addSubview(playerView)

        statusHostingView.translatesAutoresizingMaskIntoConstraints = true
        addSubview(statusHostingView, positioned: .above, relativeTo: playerView)

        skipHostingView.translatesAutoresizingMaskIntoConstraints = true
        addSubview(skipHostingView, positioned: .above, relativeTo: statusHostingView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        if playerView.superview === self && playerView.frame != bounds {
            playerView.frame = bounds
        }
        layoutStatusOverlay(in: self)
        if skipHostingView.superview === self {
            Self.layoutSkipOverlay(skipHostingView, in: self)
        }
    }

    func layoutStatusOverlay(in parent: NSView) {
        guard !statusHostingView.isHidden else { return }
        let size = statusHostingView.fittingSize
        let w = max(size.width, 180)
        let h = max(size.height, 90)
        let rect = NSRect(
            x: round((parent.bounds.width - w) / 2.0),
            y: round((parent.bounds.height - h) / 2.0),
            width: ceil(w),
            height: ceil(h)
        )
        if statusHostingView.frame != rect {
            statusHostingView.frame = rect
        }
    }

    static func layoutSkipOverlay(_ skipView: NSView, in parent: NSView) {
        let size = skipView.fittingSize
        let w = max(ceil(size.width), 220)
        let h = max(ceil(size.height), 44)
        // parent is standard unflipped NSView (y=0 at bottom); y=96 places pill cleanly above AVPlayerView floating bar
        let yPos: CGFloat = parent.isFlipped ? max(0, parent.bounds.height - h - 96) : 96
        let rect = NSRect(
            x: max(16, parent.bounds.width - w - 24),
            y: yPos,
            width: w,
            height: h
        )
        if skipView.frame != rect {
            skipView.frame = rect
        }
    }
}

struct NativeAVPlayerView: NSViewRepresentable {
    @ObservedObject var session: PlayerSession
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeNSView(context: Context) -> PlayerContainerNSView {
        let playerView = InteractiveAVPlayerView(frame: .zero)
        playerView.session = session
        playerView.player = session.player
        playerView.controlsStyle = .floating
        playerView.allowsPictureInPicturePlayback = true
        playerView.showsFullScreenToggleButton = true
        playerView.updatesNowPlayingInfoCenter = true
        playerView.videoGravity = .resizeAspect
        playerView.pictureInPictureDelegate = context.coordinator
        playerView.delegate = context.coordinator
        playerView.actionPopUpButtonMenu = session.buildActionMenu()

        let statusRoot = PlayerStatusCardView(session: session)
            .environmentObject(themeManager)
        let statusView = NSHostingView(rootView: statusRoot)
        statusView.sizingOptions = [.intrinsicContentSize]

        let skipRoot = SkipOpeningButtonView(session: session)
            .environmentObject(themeManager)
        let skipView = NSHostingView(rootView: skipRoot)
        skipView.sizingOptions = [.intrinsicContentSize]

        let container = PlayerContainerNSView(
            playerView: playerView,
            statusHostingView: statusView,
            skipHostingView: skipView
        )

        context.coordinator.containerView = container
        session.playerViewRef = playerView
        session.skipButtonViewRef = skipView
        context.coordinator.observeWindowFullscreen(for: playerView)
        return container
    }

    func updateNSView(_ nsView: PlayerContainerNSView, context: Context) {
        let playerView = nsView.playerView
        playerView.session = session
        if playerView.player !== session.player {
            playerView.player = session.player
        }

        let showOverlays = appState.isOnPlayerPage || session.isWindowFullscreen
        let shouldShowStatus = showOverlays && (session.isLoading || session.errorMessage != nil)
        let shouldShowSkip = showOverlays && (session.activeSkipEnd != nil)

        nsView.statusHostingView.isHidden = !shouldShowStatus
        nsView.skipHostingView.isHidden = !shouldShowSkip

        playerView.actionPopUpButtonMenu = session.buildActionMenu()
        session.playerViewRef = playerView
        session.skipButtonViewRef = nsView.skipHostingView

        if let skipParent = nsView.skipHostingView.superview, skipParent !== nsView {
            PlayerContainerNSView.layoutSkipOverlay(nsView.skipHostingView, in: skipParent)
        } else {
            nsView.needsLayout = true
            nsView.layoutSubtreeIfNeeded()
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: PlayerContainerNSView,
        context: Context
    ) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height,
              w.isFinite, h.isFinite else {
            return nil
        }
        return CGSize(width: w, height: h)
    }

    @MainActor
    final class Coordinator: NSObject, AVPlayerViewPictureInPictureDelegate, AVPlayerViewDelegate {
        let session: PlayerSession
        weak var containerView: PlayerContainerNSView?
        private var isRestoringUI = false
        nonisolated(unsafe) private var enterFSObserver: NSObjectProtocol?
        nonisolated(unsafe) private var exitFSObserver: NSObjectProtocol?
        nonisolated(unsafe) private var fsFrameObserver: NSObjectProtocol?

        init(session: PlayerSession) {
            self.session = session
        }

        deinit {
            if let enterFSObserver { NotificationCenter.default.removeObserver(enterFSObserver) }
            if let exitFSObserver { NotificationCenter.default.removeObserver(exitFSObserver) }
            if let fsFrameObserver { NotificationCenter.default.removeObserver(fsFrameObserver) }
        }

        func observeWindowFullscreen(for view: NSView) {
            enterFSObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didEnterFullScreenNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.session.isWindowFullscreen = true
                }
            }
            exitFSObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.session.isWindowFullscreen = false
                }
            }
        }

        // MARK: - AVPlayerViewPictureInPictureDelegate

        nonisolated func playerViewShouldAutomaticallyDismissAtPicture(
            inPictureStart playerView: AVPlayerView
        ) -> Bool {
            false
        }

        nonisolated func playerViewDidStartPicture(inPicture playerView: AVPlayerView) {
            Task { @MainActor in
                self.isRestoringUI = false
                self.session.isPiPActive = true
            }
        }

        nonisolated func playerView(
            _ playerView: AVPlayerView,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            nonisolated(unsafe) let handler = completionHandler
            MainActor.assumeIsolated {
                self.isRestoringUI = true
                self.session.restorePlayerPageFromPiP()
                handler(true)
            }
        }

        nonisolated func playerViewDidStopPicture(inPicture playerView: AVPlayerView) {
            Task { @MainActor in
                let wasRestoring = self.isRestoringUI
                self.isRestoringUI = false
                self.session.isPiPActive = false
                if !wasRestoring, self.session.appState?.isOnPlayerPage != true {
                    self.session.stopAndCleanup()
                }
            }
        }

        // MARK: - AVPlayerViewDelegate (re-parents skip button if AVPlayerView uses its own fullscreen window)

        nonisolated func playerViewWillEnterFullScreen(_ playerView: AVPlayerView) {
            Task { @MainActor in
                self.session.isWindowFullscreen = true
            }
        }

        nonisolated func playerViewDidEnterFullScreen(_ playerView: AVPlayerView) {
            Task { @MainActor in
                self.session.isWindowFullscreen = true
                guard let container = self.containerView,
                      let fsSuper = playerView.superview,
                      fsSuper !== container else { return }
                let skipView = container.skipHostingView
                skipView.removeFromSuperview()
                fsSuper.addSubview(skipView, positioned: .above, relativeTo: playerView)
                skipView.autoresizingMask = [.minXMargin, .maxYMargin]
                PlayerContainerNSView.layoutSkipOverlay(skipView, in: fsSuper)
            }
        }

        nonisolated func playerViewDidExitFullScreen(_ playerView: AVPlayerView) {
            Task { @MainActor in
                self.session.isWindowFullscreen = false
                guard let container = self.containerView else { return }
                let skipView = container.skipHostingView
                if skipView.superview !== container {
                    skipView.removeFromSuperview()
                    skipView.autoresizingMask = []
                    container.addSubview(skipView, positioned: .above, relativeTo: container.statusHostingView)
                    container.needsLayout = true
                }
            }
        }
    }
}
#else
import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Native iOS/iPadOS player host using a dedicated non-overlapping top header bar
/// and independent Liquid Glass inline transport controls where the progress bar capsule
/// and "•••" options menu remain decoupled (preventing iPadOS Liquid Glass menu morphing
/// from collapsing the scrubber), while Fullscreen presents native AVPlayerViewController.
struct NativeAVPlayerView: View {
    @ObservedObject var session: PlayerSession
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager

    @State private var controlsVisible: Bool = true
    @State private var isScrubbing: Bool = false
    @State private var scrubPosition: Double = 0.0
    @State private var autoHideTask: Task<Void, Never>?
    @State private var fullscreenRequestToken: Int = 0

    private var displayPosition: Double {
        isScrubbing ? scrubPosition : session.currentPosition
    }

    var body: some View {
        VStack(spacing: 0) {
            // Dedicated top bar strictly above the video area.
            HStack(spacing: 10) {
                Button {
                    appState.pop()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                        Text("Назад")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(.white.opacity(0.14)).interactive(), in: .capsule)

                VStack(alignment: .leading, spacing: 1) {
                    Text(session.currentItem?.title ?? "Плеер")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !session.episodeHeaderSubtitle.isEmpty {
                        Text(session.episodeHeaderSubtitle)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                }
                .layoutPriority(0)

                Spacer(minLength: 6)

                if session.canGoPrevious {
                    Button {
                        session.goPreviousEpisode()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.white.opacity(0.14)).interactive(), in: .circle)
                    .accessibilityLabel("Предыдущая серия")
                }

                if session.canGoNext {
                    Button {
                        session.goNextEpisode()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.white.opacity(0.14)).interactive(), in: .circle)
                    .accessibilityLabel("Следующая серия")
                }

                if session.availableQualities.count > 1 {
                    Menu {
                        ForEach(session.availableQualities, id: \.self) { q in
                            Button {
                                session.selectQuality(q)
                            } label: {
                                if q == session.activeQuality {
                                    Label("\(q)p", systemImage: "checkmark")
                                } else {
                                    Text("\(q)p")
                                }
                            }
                        }
                    } label: {
                        Text("\(session.activeQuality)p")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                    }
                    .glassEffect(.regular.tint(.white.opacity(0.14)).interactive(), in: .capsule)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black.ignoresSafeArea(edges: .top))

            Divider()
                .overlay(Color.white.opacity(0.12))

            // Video area below the top bar with independent Liquid Glass inline controls.
            ZStack {
                IOSPlayerSurfaceRepresentable(
                    session: session,
                    fullscreenRequestToken: fullscreenRequestToken
                )
                .ignoresSafeArea(edges: [.bottom, .horizontal])
                .contentShape(Rectangle())
                .onTapGesture {
                    toggleControlsVisibility()
                }

                if controlsVisible {
                    controlsLegibilityScrim
                        .ignoresSafeArea(edges: [.bottom, .horizontal])
                        .allowsHitTesting(false)
                        .transition(.opacity)

                    inlineOverlayControls
                        .transition(.opacity)
                }

                // Centered loading / error card
                PlayerStatusCardView(session: session)
                    .environmentObject(themeManager)

                // Bottom-trailing Skip Opening button (only shown inside OP/ED skip segment)
                if session.activeSkipEnd != nil {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            SkipOpeningButtonView(session: session)
                                .environmentObject(themeManager)
                                .padding(.trailing, 20)
                                .padding(.bottom, controlsVisible ? 70 : 22)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: controlsVisible)
            .animation(.easeInOut(duration: 0.2), value: session.activeSkipEnd != nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            revealControlsAndScheduleHide()
        }
        .onDisappear {
            autoHideTask?.cancel()
            autoHideTask = nil
        }
        .onChange(of: session.isPlaying) { _, playing in
            if playing && controlsVisible {
                scheduleControlsAutoHide()
            } else if !playing {
                autoHideTask?.cancel()
            }
        }
    }

    private var controlsLegibilityScrim: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.45), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 90)
            Spacer()
            LinearGradient(
                colors: [.clear, .black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 110)
        }
    }

    private var inlineOverlayControls: some View {
        ZStack {
            VStack(spacing: 0) {
                // Top corner window actions (Fullscreen, PiP, Mute)
                HStack(spacing: 10) {
                    Button {
                        fullscreenRequestToken &+= 1
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .circle)
                    .accessibilityLabel("На весь экран")

                    if AVPictureInPictureController.isPictureInPictureSupported() {
                        Button {
                            session.togglePiP()
                            scheduleControlsAutoHide()
                        } label: {
                            Image(systemName: "pip.enter")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .circle)
                        .opacity(session.isPiPPossible ? 1.0 : 0.45)
                        .disabled(!session.isPiPPossible)
                        .accessibilityLabel("Картинка в картинке")
                    }

                    Spacer()

                    Button {
                        session.toggleMute()
                        scheduleControlsAutoHide()
                    } label: {
                        Image(systemName: session.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .circle)
                    .accessibilityLabel(session.isMuted ? "Включить звук" : "Выключить звук")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                // Bottom transport row: progress bar capsule and "•••" menu are separate glass views
                // so opening the menu morphs only the "•••" button and keeps the progress bar visible.
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Text(formatPlayerTime(displayPosition))
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .fixedSize()

                        LiquidGlassScrubber(
                            position: displayPosition,
                            duration: session.duration,
                            isScrubbing: $isScrubbing,
                            scrubPosition: $scrubPosition,
                            onScrubStarted: {
                                autoHideTask?.cancel()
                            },
                            onSeekCommit: { target in
                                session.seek(to: target)
                                scheduleControlsAutoHide()
                            }
                        )

                        Text("-\(formatPlayerTime(max(0, session.duration - displayPosition)))")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.78))
                            .fixedSize()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .capsule)

                    moreOptionsMenu
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }

            // Center Play/Pause + ±10s controls
            if !session.isLoading && session.errorMessage == nil {
                HStack(spacing: 28) {
                    Button {
                        session.seekRelative(-10)
                        scheduleControlsAutoHide()
                    } label: {
                        Image(systemName: "gobackward.10")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .circle)
                    .accessibilityLabel("Назад на 10 секунд")

                    Button {
                        session.togglePlayPause()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 62, height: 62)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .circle)
                    .accessibilityLabel(session.isPlaying ? "Пауза" : "Воспроизвести")

                    Button {
                        session.seekRelative(10)
                        scheduleControlsAutoHide()
                    } label: {
                        Image(systemName: "goforward.10")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .circle)
                    .accessibilityLabel("Вперёд на 10 секунд")
                }
            }
        }
    }

    private var moreOptionsMenu: some View {
        Menu {
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    Button {
                        session.setPlaybackRate(Float(rate))
                        scheduleControlsAutoHide()
                    } label: {
                        if abs(Double(session.playbackRate) - rate) < 0.01 {
                            Label(formatPlaybackSpeed(rate), systemImage: "checkmark")
                        } else {
                            Text(formatPlaybackSpeed(rate))
                        }
                    }
                }
            } label: {
                Label("Скорость", systemImage: "speedometer")
            }

            if !session.audioOptions.isEmpty {
                Menu {
                    ForEach(session.audioOptions) { opt in
                        Button {
                            session.selectAudioOption(opt.id)
                            scheduleControlsAutoHide()
                        } label: {
                            if session.selectedAudioOptionIndex == opt.id {
                                Label(opt.title, systemImage: "checkmark")
                            } else {
                                Text(opt.title)
                            }
                        }
                    }
                } label: {
                    Label("Аудио", systemImage: "waveform")
                }
            }

            if !session.subtitleOptions.isEmpty {
                Menu {
                    Button {
                        session.selectSubtitleOption(nil)
                        scheduleControlsAutoHide()
                    } label: {
                        if session.selectedSubtitleOptionIndex == nil {
                            Label("Выкл", systemImage: "checkmark")
                        } else {
                            Text("Выкл")
                        }
                    }
                    ForEach(session.subtitleOptions) { opt in
                        Button {
                            session.selectSubtitleOption(opt.id)
                            scheduleControlsAutoHide()
                        } label: {
                            if session.selectedSubtitleOptionIndex == opt.id {
                                Label(opt.title, systemImage: "checkmark")
                            } else {
                                Text(opt.title)
                            }
                        }
                    }
                } label: {
                    Label("Субтитры", systemImage: "captions.bubble")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .contentShape(.circle)
        }
        .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: .circle)
        .accessibilityLabel("Дополнительные параметры")
    }

    private func toggleControlsVisibility() {
        if controlsVisible {
            autoHideTask?.cancel()
            controlsVisible = false
        } else {
            revealControlsAndScheduleHide()
        }
    }

    private func revealControlsAndScheduleHide() {
        controlsVisible = true
        scheduleControlsAutoHide()
    }

    private func scheduleControlsAutoHide() {
        autoHideTask?.cancel()
        guard session.isPlaying && !isScrubbing else { return }
        autoHideTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            if session.isPlaying && !isScrubbing {
                controlsVisible = false
            }
        }
    }

    private func formatPlayerTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func formatPlaybackSpeed(_ rate: Double) -> String {
        if abs(rate - 1.0) < 0.01 { return "1× (Обычная)" }
        if rate.truncatingRemainder(dividingBy: 1.0) == 0 {
            return "\(Int(rate))×"
        }
        return String(format: "%g×", rate)
    }
}

private struct LiquidGlassScrubber: View {
    let position: Double
    let duration: Double
    @Binding var isScrubbing: Bool
    @Binding var scrubPosition: Double
    let onScrubStarted: () -> Void
    let onSeekCommit: (Double) -> Void

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(0, position / duration), 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let trackHeight: CGFloat = isScrubbing ? 10 : 6
            let filledWidth = max(trackHeight, width * fraction)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.26))
                    .frame(height: trackHeight)

                Capsule()
                    .fill(Color.white)
                    .frame(width: min(width, filledWidth), height: trackHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isScrubbing {
                            isScrubbing = true
                            onScrubStarted()
                        }
                        let ratio = min(max(0, value.location.x / width), 1)
                        scrubPosition = ratio * max(duration, 0)
                    }
                    .onEnded { value in
                        let ratio = min(max(0, value.location.x / width), 1)
                        let target = ratio * max(duration, 0)
                        scrubPosition = target
                        isScrubbing = false
                        onSeekCommit(target)
                    }
            )
            .animation(.easeOut(duration: 0.14), value: isScrubbing)
        }
        .frame(height: 28)
    }
}

private final class PlayerLayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // swiftlint:disable:next force_cast
        layer as! AVPlayerLayer
    }
}

private final class FullscreenAVPlayerViewController: AVPlayerViewController {
    var onDismissCleanup: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            onDismissCleanup?()
        }
    }
}

private struct IOSPlayerSurfaceRepresentable: UIViewRepresentable {
    @ObservedObject var session: PlayerSession
    let fullscreenRequestToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> PlayerLayerContainerView {
        let view = PlayerLayerContainerView(frame: .zero)
        view.backgroundColor = .black
        view.playerLayer.backgroundColor = UIColor.black.cgColor
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = session.player

        context.coordinator.surfaceView = view
        context.coordinator.setupPiPIfSupported(for: view.playerLayer)
        context.coordinator.lastHandledFullscreenToken = fullscreenRequestToken
        return view
    }

    func updateUIView(_ uiView: PlayerLayerContainerView, context: Context) {
        context.coordinator.surfaceView = uiView
        if !context.coordinator.isPresentingFullscreen &&
            !session.isPiPActive &&
            uiView.playerLayer.player !== session.player {
            uiView.playerLayer.player = session.player
        }

        if fullscreenRequestToken != context.coordinator.lastHandledFullscreenToken {
            context.coordinator.lastHandledFullscreenToken = fullscreenRequestToken
            Task { @MainActor in
                context.coordinator.presentNativeFullscreen(from: uiView)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency AVPictureInPictureControllerDelegate, @preconcurrency AVPlayerViewControllerDelegate {
        let session: PlayerSession
        weak var surfaceView: PlayerLayerContainerView?
        var pipController: AVPictureInPictureController?
        var pipPossibleObserver: NSKeyValueObservation?
        var isPresentingFullscreen: Bool = false
        var lastHandledFullscreenToken: Int = 0
        private var isRestoringUI = false

        init(session: PlayerSession) {
            self.session = session
        }

        deinit {
            pipPossibleObserver?.invalidate()
        }

        func setupPiPIfSupported(for layer: AVPlayerLayer) {
            guard AVPictureInPictureController.isPictureInPictureSupported(),
                  let pip = AVPictureInPictureController(playerLayer: layer) else {
                session.isPiPPossible = false
                session.pipControllerRef = nil
                return
            }
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            pip.delegate = self
            self.pipController = pip
            session.pipControllerRef = pip
            session.isPiPPossible = pip.isPictureInPicturePossible
            pipPossibleObserver = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
                let possible = controller.isPictureInPicturePossible
                Task { @MainActor [weak self] in
                    self?.session.isPiPPossible = possible
                }
            }
        }

        func presentNativeFullscreen(from view: PlayerLayerContainerView) {
            guard !isPresentingFullscreen,
                  let presenter = findTopMostViewController(from: view) else {
                return
            }
            isPresentingFullscreen = true
            session.isWindowFullscreen = true
            view.playerLayer.player = nil

            let avpvc = FullscreenAVPlayerViewController()
            avpvc.player = session.player
            avpvc.showsPlaybackControls = true
            avpvc.allowsPictureInPicturePlayback = true
            avpvc.updatesNowPlayingInfoCenter = false
            avpvc.delegate = self
            avpvc.modalPresentationStyle = .fullScreen
            avpvc.onDismissCleanup = { [weak self, weak avpvc] in
                guard let self else { return }
                self.isPresentingFullscreen = false
                self.session.isWindowFullscreen = false
                if !self.session.isPiPActive {
                    avpvc?.player = nil
                    self.surfaceView?.playerLayer.player = self.session.player
                }
            }

            presenter.present(avpvc, animated: true)
        }

        private func findTopMostViewController(from view: UIView) -> UIViewController? {
            var responder: UIResponder? = view
            var baseVC: UIViewController?
            while let next = responder?.next {
                if let vc = next as? UIViewController {
                    baseVC = vc
                    break
                }
                responder = next
            }
            if baseVC == nil {
                baseVC = view.window?.rootViewController
            }
            var top = baseVC
            while let presented = top?.presentedViewController, !presented.isBeingDismissed {
                top = presented
            }
            return top
        }

        // MARK: - AVPictureInPictureControllerDelegate

        func pictureInPictureControllerWillStartPictureInPicture(
            _ pictureInPictureController: AVPictureInPictureController
        ) {
            isRestoringUI = false
            session.isPiPActive = true
        }

        func pictureInPictureController(
            _ pictureInPictureController: AVPictureInPictureController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            isRestoringUI = true
            session.restorePlayerPageFromPiP()
            completionHandler(true)
        }

        func pictureInPictureControllerDidStopPictureInPicture(
            _ pictureInPictureController: AVPictureInPictureController
        ) {
            let wasRestoring = isRestoringUI
            isRestoringUI = false
            session.isPiPActive = false
            if !wasRestoring, session.appState?.isOnPlayerPage != true {
                session.stopAndCleanup()
            } else if !isPresentingFullscreen {
                surfaceView?.playerLayer.player = session.player
            }
        }

        // MARK: - AVPlayerViewControllerDelegate (for fullscreen PiP)

        func playerViewControllerWillStartPictureInPicture(
            _ playerViewController: AVPlayerViewController
        ) {
            isRestoringUI = false
            session.isPiPActive = true
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            isRestoringUI = true
            session.restorePlayerPageFromPiP()
            completionHandler(true)
        }

        func playerViewControllerDidStopPictureInPicture(
            _ playerViewController: AVPlayerViewController
        ) {
            let wasRestoring = isRestoringUI
            isRestoringUI = false
            session.isPiPActive = false
            if !wasRestoring, session.appState?.isOnPlayerPage != true {
                session.stopAndCleanup()
            } else if !isPresentingFullscreen {
                surfaceView?.playerLayer.player = session.player
            }
        }
    }
}
#endif
