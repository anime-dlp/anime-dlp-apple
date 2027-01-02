#if os(macOS)
import AppKit
#endif
import SwiftUI

/// Wrapping flow layout for genre pills (like Gtk.FlowBox).
struct FlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            maxUsedWidth = max(maxUsedWidth, x + size.width)
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxUsedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct DetailsPageView: View {
    let initialItem: AnimeItem
    let onStartPlayback: (AnimeItem, TranslationOptionDTO, Int, Int) -> Void

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var containerWidth: CGFloat = 800
    @State private var details: AnimeDetailsDTO?
    @State private var isLoading: Bool = true
    @State private var posterImage: PlatformImage?
    @State private var isPosterViewerPresented: Bool = false
    @State private var relatedItems: [RelatedAnimeDTO] = []
    @State private var selectedTranslationIdx: Int = 0
    @State private var checkedEpisodes: Set<Int> = []
    @State private var shareButtonFrame: CGRect = .zero
    @State private var watchState: WatchStateDTO = WatchStateDTO(
        watchedEpisodes: [], positions: [:], formattedPositions: [:], isFullyWatched: false
    )

    private var isFavorite: Bool {
        appState.isFavorite(details?.shikimoriId ?? initialItem.shikimoriId)
    }

    var body: some View {
        Group {
            if isLoading {
                ScrollView {
                    ProgressView("Загрузка информации…")
                        .controlSize(.large)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            } else if let details {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        headerSection(details)

                        if let desc = details.description, !desc.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Описание")
                                    .font(.headline)
                                    .foregroundStyle(themeManager.colors.primaryText)

                                Text(desc)
                                    .font(.body)
                                    .foregroundStyle(themeManager.colors.primaryText)
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        if !relatedItems.isEmpty {
                            relatedSection
                        }

                        translationSection(details)

                        episodesSection(details)
                    }
                    .padding(22)
                    .padding(.bottom, 12)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bottomActionBar(details)
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { newWidth in
                    if newWidth > 0 {
                        containerWidth = newWidth
                    }
                }
            }
        }
        .navigationTitle("")
        .toolbarTitleDisplayMode(.inline)
        .background(themeManager.colors.viewBackground.ignoresSafeArea())
        .task(id: initialItem.id) {
            await loadAll()
        }
        .onAppear {
            Task { await refreshWatchStateOnly() }
        }
        .onChange(of: appState.watchHistoryGeneration) { _, _ in
            Task { await refreshWatchStateOnly() }
        }
        .posterViewer(
            isPresented: $isPosterViewerPresented,
            image: posterImage,
            title: details?.title ?? initialItem.title
        )
    }

    // MARK: - Sections

    private var isCompactLayout: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact || containerWidth < 560
        #else
        return containerWidth < 560
        #endif
    }

    @ViewBuilder
    private func headerSection(_ d: AnimeDetailsDTO) -> some View {
        if isCompactLayout {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    posterView(width: 186, height: 260)
                    Spacer()
                }
                headerMetadataColumn(d, compact: true)
            }
        } else {
            HStack(alignment: .top, spacing: 20) {
                posterView(width: 200, height: 280)
                headerMetadataColumn(d, compact: false)
            }
        }
    }

    private func posterView(width: CGFloat, height: CGFloat) -> some View {
        Button {
            if posterImage != nil {
                isPosterViewerPresented = true
            }
        } label: {
            Group {
                if let img = posterImage {
                    Image(platformImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        themeManager.colors.cardBackground
                        Image(systemName: "film")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(themeManager.colors.secondaryText.opacity(0.5))
                    }
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .disabled(posterImage == nil)
        .help(posterImage == nil ? "" : "Открыть постер на весь экран")
    }

    private func headerMetadataColumn(_ d: AnimeDetailsDTO, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                Text(d.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(themeManager.colors.primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let orig = d.titleOrig, !orig.isEmpty {
                    Text(orig)
                        .font(.callout)
                        .foregroundStyle(themeManager.colors.secondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    headerActionButtons(d)
                    Spacer()
                }
                .padding(.top, 2)

                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        playbackActionButtons(d, fullWidth: true, includeClips: false)
                    }
                    clipsActionButton(d, fullWidth: true)
                }
                .padding(.top, 4)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Text(d.title)
                        .font(.title.weight(.bold))
                        .foregroundStyle(themeManager.colors.primaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    headerActionButtons(d)
                }

                if let orig = d.titleOrig, !orig.isEmpty {
                    Text(orig)
                        .font(.title3)
                        .foregroundStyle(themeManager.colors.secondaryText)
                        .textSelection(.enabled)
                }
            }

            if !d.genres.isEmpty {
                FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(d.genres, id: \.self) { genre in
                        Text(genre)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(themeManager.colors.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(themeManager.colors.accent.opacity(0.16))
                            )
                            .glassEffect(themeManager.barGlass, in: .capsule)
                    }
                }
                .padding(.vertical, 2)
            }

            if compact {
                if !d.detailRows.isEmpty {
                    infoSectionBlock(d)
                        .padding(.top, 4)
                }

                if shouldShowRatingBlock(d) {
                    ratingBlockButton(d, compact: true)
                        .padding(.top, 4)
                }
            } else if !d.detailRows.isEmpty || shouldShowRatingBlock(d) {
                HStack(alignment: .top, spacing: 24) {
                    if !d.detailRows.isEmpty {
                        infoSectionBlock(d)
                    }

                    if shouldShowRatingBlock(d) {
                        ratingBlockButton(d, compact: false)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, 4)
            }
        }
    }

    private func shouldShowRatingBlock(_ d: AnimeDetailsDTO) -> Bool {
        d.score != nil || !d.shikimoriId.isEmpty
    }

    private func infoSectionBlock(_ d: AnimeDetailsDTO) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Информация")
                .font(.headline)
                .foregroundStyle(themeManager.colors.primaryText)

            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(d.detailRows) { row in
                    GridRow {
                        Text(row.label)
                            .font(.callout)
                            .foregroundStyle(themeManager.colors.secondaryText)
                            .gridColumnAlignment(.leading)
                        Text(row.value)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(themeManager.colors.primaryText)
                    }
                }
            }
        }
    }

    private func ratingBlockButton(_ d: AnimeDetailsDTO, compact: Bool) -> some View {
        Button {
            appState.push(
                .reviews(
                    title: d.title,
                    shikimoriId: d.shikimoriId,
                    shikimoriUrl: d.shikimoriUrl,
                    score: d.score,
                    votes: d.votes
                )
            )
        } label: {
            Group {
                if compact {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Рейтинг")
                                .font(.headline)
                                .foregroundStyle(themeManager.colors.primaryText)

                            StarRatingView(
                                scoreOutOfTen: d.score ?? 0,
                                starFont: .title3,
                                activeColor: .yellow
                            )
                        }

                        Spacer(minLength: 8)

                        VStack(alignment: .trailing, spacing: 2) {
                            if let score = d.score, score > 0 {
                                Text(String(format: "%.2f", score))
                                    .font(.title2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(themeManager.colors.primaryText)
                            } else {
                                Text("Отзывы")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(themeManager.colors.primaryText)
                            }
                            if let votes = d.votes, votes > 0 {
                                Text("\(votes) голосов")
                                    .font(.caption)
                                    .foregroundStyle(themeManager.colors.secondaryText)
                            }
                            HStack(spacing: 3) {
                                Text("Отзывы")
                                Image(systemName: "chevron.right")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(themeManager.colors.accent)
                            .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center) {
                            Text("Рейтинг")
                                .font(.headline)
                                .foregroundStyle(themeManager.colors.primaryText)
                            Spacer()
                            HStack(spacing: 3) {
                                Text("Отзывы")
                                Image(systemName: "chevron.right")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(themeManager.colors.accent)
                        }

                        StarRatingView(
                            scoreOutOfTen: d.score ?? 0,
                            starFont: .title2,
                            activeColor: .yellow,
                            spacing: 6
                        )

                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let score = d.score, score > 0 {
                                Text(String(format: "%.2f", score))
                                    .font(.title.monospacedDigit().weight(.bold))
                                    .foregroundStyle(themeManager.colors.primaryText)
                            }
                            if let votes = d.votes, votes > 0 {
                                Text("(\(votes) голосов)")
                                    .font(.callout)
                                    .foregroundStyle(themeManager.colors.secondaryText)
                            } else if d.score == nil {
                                Text("Открыть отзывы Shikimori")
                                    .font(.callout)
                                    .foregroundStyle(themeManager.colors.secondaryText)
                            }
                        }
                    }
                    .frame(minWidth: 210, maxWidth: 268, alignment: .leading)
                }
            }
            .padding(16)
            .themedCard(cornerRadius: 16)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .glassEffect(themeManager.interactiveGlass, in: .rect(cornerRadius: 16))
        }
        .frame(maxWidth: compact ? .infinity : 300, alignment: .leading)
        .buttonStyle(.plain)
        .disabled(d.shikimoriId.isEmpty)
        .help("Открыть отзывы на Shikimori")
    }

    private func headerActionButtons(_ d: AnimeDetailsDTO) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if let shikiURLStr = d.shikimoriUrl, let shikiURL = URL(string: shikiURLStr) {
                Link(destination: shikiURL) {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                        Text("Shikimori")
                            .lineLimit(1)
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(themeManager.colors.primaryText)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                }
                .fixedSize(horizontal: true, vertical: false)
                .buttonStyle(.plain)
                .contentShape(.capsule)
                .glassEffect(themeManager.interactiveGlass, in: .capsule)
                .help("Открыть на Shikimori (\(shikiURLStr))")
                Button {
                    PlatformShare.share(items: [shikiURL], sourceRect: shareButtonFrame)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(themeManager.colors.primaryText)
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .contentShape(.circle)
                .glassEffect(themeManager.interactiveGlass, in: .circle)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    shareButtonFrame = frame
                }
                .help("Поделиться ссылкой на Shikimori")
            }
            Button {
                toggleFavorite(d)
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(isFavorite ? Color.yellow : themeManager.colors.primaryText)
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(.plain)
            .contentShape(.circle)
            .glassEffect(themeManager.interactiveGlass, in: .circle)
            .help(isFavorite ? "Убрать из избранного" : "Добавить в избранное")
        }
    }

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Связанные аниме")
                .font(.headline)
                .foregroundStyle(themeManager.colors.primaryText)

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(relatedItems) { rel in
                        RelatedCardView(related: rel) {
                            if rel.shikimoriId == nil || rel.shikimoriId?.isEmpty == true {
                                appState.showToast("Не удалось открыть «\(rel.title)»")
                            } else {
                                appState.openAnimeDetails(rel.toAnimeItem())
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func translationSection(_ d: AnimeDetailsDTO) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Озвучка")
                .font(.headline)
                .foregroundStyle(themeManager.colors.primaryText)

            HStack {
                if d.translations.isEmpty {
                    Text("Нет доступных озвучек")
                        .foregroundStyle(themeManager.colors.secondaryText)
                } else {
                    Picker(
                        "",
                        selection: Binding(
                            get: { selectedTranslationIdx },
                            set: { newIdx in
                                selectedTranslationIdx = newIdx
                                onTranslationChanged(d)
                            }
                        )
                    ) {
                        ForEach(Array(d.translations.enumerated()), id: \.offset) { idx, t in
                            Text(t.displayTitle).tag(idx)
                        }
                    }
                    .labelsHidden()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .themedCard(cornerRadius: 14)
        }
    }

    private func episodesSection(_ d: AnimeDetailsDTO) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Серии")
                    .font(.headline)
                    .foregroundStyle(themeManager.colors.primaryText)
                Spacer()
                if !d.isMovie && d.seriesCount > 0 {
                    selectAllButton(d)
                }
            }

            if d.isMovie {
                movieRow(d)
                    .themedCard(cornerRadius: 14)
            } else if d.seriesCount > 0 {
                let range = activeEpisodeRange(d)
                VStack(spacing: 0) {
                    ForEach(1...d.seriesCount, id: \.self) { ep in
                        let inRange = range.contains(ep)
                        episodeRow(d: d, episode: ep, inRange: inRange)
                        if ep < d.seriesCount {
                            Divider().padding(.leading, 44)
                        }
                    }
                }
                .themedCard(cornerRadius: 14)
            }
        }
    }

    private func selectAllButton(_ d: AnimeDetailsDTO) -> some View {
        let selectable = Array(activeEpisodeRange(d))
        let selectedInSelectable = selectable.filter { checkedEpisodes.contains($0) }
        let allSelected = !selectable.isEmpty && selectedInSelectable.count == selectable.count
        let isMixed = !selectedInSelectable.isEmpty && !allSelected

        let iconName: String = {
            if allSelected { return "checkmark.square.fill" }
            if isMixed { return "minus.square.fill" }
            return "square"
        }()

        return Button {
            if allSelected {
                checkedEpisodes.subtract(selectable)
            } else {
                checkedEpisodes.formUnion(selectable)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .foregroundStyle(
                        (allSelected || isMixed) ? themeManager.colors.accent : themeManager.colors.secondaryText
                    )
                Text("Выбрать все")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(themeManager.colors.primaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selectable.isEmpty)
    }

    private func movieRow(_ d: AnimeDetailsDTO) -> some View {
        let watched = watchState.watchedSet.contains(0)
        let posText = watchState.formattedPositions["0"]
        let subtitle: String = {
            if watched { return "Просмотрено" }
            if let posText { return "Остановились на \(posText)" }
            return "Определено как фильм"
        }()

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Фильм")
                    .font(.body.weight(.medium))
                    .foregroundStyle(watched ? Color.green : themeManager.colors.primaryText)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(watched ? Color.green.opacity(0.85) : themeManager.colors.secondaryText)
            }
            Spacer()
            Button {
                playEpisode(d, episode: 0)
            } label: {
                Image(systemName: "play.fill")
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .help("Смотреть")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func episodeRow(d: AnimeDetailsDTO, episode: Int, inRange: Bool) -> some View {
        let isChecked = checkedEpisodes.contains(episode)
        let watched = watchState.watchedSet.contains(episode)
        let posText = watchState.formattedPositions[String(episode)]
        let subtitle: String? = {
            if watched { return "Просмотрено" }
            if let posText { return "Остановились на \(posText)" }
            return nil
        }()

        return HStack(spacing: 12) {
            Button {
                guard inRange else { return }
                if isChecked {
                    checkedEpisodes.remove(episode)
                } else {
                    checkedEpisodes.insert(episode)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(
                            isChecked ? themeManager.colors.accent : themeManager.colors.secondaryText
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Серия \(episode)")
                            .font(.body.weight(watched ? .semibold : .regular))
                            .foregroundStyle(watched ? Color.green : themeManager.colors.primaryText)
                        if let subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(watched ? Color.green.opacity(0.85) : themeManager.colors.secondaryText)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!inRange)
            .opacity(inRange ? 1.0 : 0.4)

            if let dur = d.duration, dur > 0 {
                Text("~\(dur) мин")
                    .font(.caption)
                    .foregroundStyle(themeManager.colors.secondaryText)
            }

            Button {
                playEpisode(d, episode: episode)
            } label: {
                Image(systemName: "play.fill")
                    .font(.callout)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.glass)
            .disabled(!inRange)
            .help("Смотреть серию \(episode)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(watched ? Color.green.opacity(0.06) : Color.clear)
    }

    @ViewBuilder
    private func clipsActionButton(_ d: AnimeDetailsDTO, fullWidth: Bool) -> some View {
        Button {
            openAnimeClips(d)
        } label: {
            Label("Клипы β", systemImage: "play.square.stack")
                .lineLimit(1)
        }
        .buttonStyle(GlassPillButtonStyle(fullWidth: fullWidth))
        .disabled(d.translations.isEmpty)
        .help("Смотреть бесконечную ленту клипов по этому аниме")
    }

    @ViewBuilder
    private func playbackActionButtons(_ d: AnimeDetailsDTO, fullWidth: Bool, includeClips: Bool = true) -> some View {
        let nextEp = nextPlayEpisode(d)
        let playTooltip = d.isMovie ? "Воспроизвести фильм" : "Воспроизвести (серия \(nextEp))"

        if includeClips {
            clipsActionButton(d, fullWidth: fullWidth)
        }

        Button {
            playEpisode(d, episode: nextEp)
        } label: {
            Label("Воспроизвести", systemImage: "play.fill")
                .lineLimit(1)
        }
        .buttonStyle(GlassPillButtonStyle(fullWidth: fullWidth))
        .disabled(d.translations.isEmpty)
        .help(playTooltip)

        Button {
            startDownloadFlow(d)
        } label: {
            Label("Скачать", systemImage: "arrow.down.circle.fill")
                .lineLimit(1)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(SuggestedPillButtonStyle())
        .disabled(d.translations.isEmpty)
    }

    @ViewBuilder
    private func bottomActionBar(_ d: AnimeDetailsDTO) -> some View {
        if !isCompactLayout {
            HStack(spacing: 12) {
                Spacer()
                playbackActionButtons(d, fullWidth: false)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background {
                Rectangle()
                    .fill(themeManager.colors.windowBackground.opacity(0.88))
                    .glassEffect(themeManager.barGlass, in: .rect(cornerRadius: 0))
                    .ignoresSafeArea(edges: .bottom)
            }
            .overlay(alignment: .top) {
                Divider().opacity(0.35)
            }
        }
    }

    // MARK: - Logic

    private func currentTranslation(_ d: AnimeDetailsDTO) -> TranslationOptionDTO? {
        d.translation(at: selectedTranslationIdx)
    }

    private func activeEpisodeRange(_ d: AnimeDetailsDTO) -> ClosedRange<Int> {
        d.activeEpisodeRange(for: currentTranslation(d))
    }

    private func nextPlayEpisode(_ d: AnimeDetailsDTO) -> Int {
        var copy = d
        copy.watchState = watchState
        return copy.resumeEpisode(for: currentTranslation(d))
    }

    private func onTranslationChanged(_ d: AnimeDetailsDTO) {
        if let t = currentTranslation(d) {
            Task {
                await PythonBridge.shared.saveSelectedTranslation(
                    shikimoriId: d.shikimoriId,
                    translationRawJson: t.rawJson
                )
            }
        }
        let range = activeEpisodeRange(d)
        checkedEpisodes = checkedEpisodes.filter { range.contains($0) }
    }

    private func toggleFavorite(_ d: AnimeDetailsDTO) {
        var enrichedDetails = d
        enrichedDetails.watchState = watchState
        let item = enrichedDetails.toEnrichedAnimeItem(fallback: initialItem)
        appState.toggleFavorite(item)
    }

    private func openAnimeClips(_ d: AnimeDetailsDTO) {
        guard let t = currentTranslation(d) else {
            appState.showToast("Выберите озвучку")
            return
        }
        Task {
            await PythonBridge.shared.saveSelectedTranslation(
                shikimoriId: d.shikimoriId,
                translationRawJson: t.rawJson
            )
        }
        var enrichedDetails = d
        enrichedDetails.watchState = watchState
        let enrichedItem = enrichedDetails.toEnrichedAnimeItem(fallback: initialItem)
        appState.push(.animeClips(item: enrichedItem, translation: t))
    }

    private func playEpisode(_ d: AnimeDetailsDTO, episode: Int) {
        guard let t = currentTranslation(d) else {
            appState.showToast("Выберите озвучку")
            return
        }
        Task {
            await PythonBridge.shared.saveSelectedTranslation(
                shikimoriId: d.shikimoriId,
                translationRawJson: t.rawJson
            )
        }
        var enrichedDetails = d
        enrichedDetails.watchState = watchState
        let enrichedItem = enrichedDetails.toEnrichedAnimeItem(fallback: initialItem)
        onStartPlayback(enrichedItem, t, d.seriesCount, episode)
    }

    private func startDownloadFlow(_ d: AnimeDetailsDTO) {
        guard let t = currentTranslation(d) else {
            appState.showToast("Выберите озвучку")
            return
        }
        let eps: [Int]
        if d.isMovie {
            eps = [0]
        } else {
            eps = checkedEpisodes.sorted()
            if eps.isEmpty {
                appState.showToast("Выберите хотя бы одну серию")
                return
            }
        }

        Task {
            await PythonBridge.shared.saveSelectedTranslation(
                shikimoriId: d.shikimoriId,
                translationRawJson: t.rawJson
            )
        }

        var enrichedDetails = d
        enrichedDetails.watchState = watchState
        let enrichedItem = enrichedDetails.toEnrichedAnimeItem(fallback: initialItem)
        appState.startDownloadFlow(item: enrichedItem, translation: t, episodes: eps)
    }

    private func loadAll() async {
        isLoading = true
        // Load poster early if initialItem already has posterUrl
        if let url = initialItem.posterUrl, !url.isEmpty {
            Task {
                posterImage = await PythonBridge.shared.fetchImage(url: url)
            }
        }
        do {
            let loaded = try await PythonBridge.shared.loadAnimeDetails(rawItemJson: initialItem.rawItemJson)
            details = loaded
            appState.setFavoriteStatus(shikimoriId: loaded.shikimoriId, isFavorite: loaded.isFavorite)
            watchState = loaded.watchState
            if loaded.selectedTranslationIndex >= 0 && loaded.selectedTranslationIndex < loaded.translations.count {
                selectedTranslationIdx = loaded.selectedTranslationIndex
            } else {
                selectedTranslationIdx = 0
            }
            isLoading = false

            if posterImage == nil, let pUrl = loaded.posterUrl, !pUrl.isEmpty {
                posterImage = await PythonBridge.shared.fetchImage(url: pUrl)
            }

            if !loaded.shikimoriId.isEmpty {
                if let rels = try? await PythonBridge.shared.loadRelatedAnime(
                    shikimoriId: loaded.shikimoriId,
                    shikimoriUrl: loaded.shikimoriUrl
                ) {
                    relatedItems = rels
                }
            }
        } catch {
            isLoading = false
            appState.showToast("Ошибка получения информации: \(error.localizedDescription)")
            appState.pop()
        }
    }

    private func refreshWatchStateOnly() async {
        guard let sid = details?.shikimoriId ?? initialItem.shikimoriId, !sid.isEmpty else { return }
        if let ws = try? await PythonBridge.shared.getWatchState(shikimoriId: sid) {
            watchState = ws
        }
    }
}
