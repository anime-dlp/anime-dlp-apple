import SwiftUI

/// Shared 5-star rating view converting Shikimori's 0..10 score to half-star precision (0..5).
struct StarRatingView: View {
    let scoreOutOfTen: Double
    var starFont: Font = .caption
    var activeColor: Color = .yellow
    var inactiveColor: Color = .secondary.opacity(0.35)
    var spacing: CGFloat = 2

    private var starsValue: Double {
        let clamped = min(max(scoreOutOfTen, 0), 10)
        return (clamped).rounded() / 2.0
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<5, id: \.self) { index in
                let threshold = Double(index) + 1.0
                if starsValue >= threshold {
                    Image(systemName: "star.fill")
                        .font(starFont)
                        .foregroundStyle(activeColor)
                } else if starsValue >= threshold - 0.5 {
                    Image(systemName: "star.leadinghalf.filled")
                        .font(starFont)
                        .foregroundStyle(activeColor)
                } else {
                    Image(systemName: "star")
                        .font(starFont)
                        .foregroundStyle(inactiveColor)
                }
            }
        }
        .accessibilityLabel(String(format: "Оценка %.2g из 10", scoreOutOfTen))
    }
}

struct ReviewsPageView: View {
    let animeTitle: String
    let shikimoriId: String
    let shikimoriUrl: String?
    let score: Double?
    let votes: Int?

    @EnvironmentObject var themeManager: ThemeManager
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var containerWidth: CGFloat = 800
    @State private var selectedOpinion: ReviewOpinion = .all
    @State private var counts = ShikimoriReviewCountsDTO(all: 0, positive: 0, neutral: 0, negative: 0)
    @State private var reviews: [ShikimoriReviewDTO] = []
    @State private var currentPage: Int = 1
    @State private var hasNext: Bool = false
    @State private var isInitialLoading: Bool = true
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?
    @State private var expandedIds: Set<String> = []
    @State private var loadGeneration: Int = 0

    private var isCompactLayout: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact || containerWidth < 580
        #else
        return containerWidth < 580
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSummary

                filterTabsBar

                if isInitialLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Загрузка отзывов с Shikimori…")
                            .font(.callout)
                            .foregroundStyle(themeManager.colors.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else if let err = errorMessage, reviews.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 36))
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.body)
                            .foregroundStyle(themeManager.colors.secondaryText)
                            .multilineTextAlignment(.center)
                        Button("Повторить") {
                            Task { await loadFirstPage(for: selectedOpinion) }
                        }
                        .buttonStyle(GlassPillButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 52)
                } else if reviews.isEmpty {
                    ContentUnavailableView(
                        "Отзывов пока нет",
                        systemImage: "text.bubble",
                        description: Text("В выбранной категории нет отзывов на Shikimori.")
                    )
                    .padding(.vertical, 48)
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(reviews) { review in
                            ReviewCardView(
                                review: review,
                                isCompact: isCompactLayout,
                                isExpanded: expandedIds.contains(review.id),
                                onToggleExpand: {
                                    if expandedIds.contains(review.id) {
                                        expandedIds.remove(review.id)
                                    } else {
                                        expandedIds.insert(review.id)
                                    }
                                }
                            )
                            .onAppear {
                                if review.id == reviews.last?.id, hasNext, !isLoadingMore {
                                    Task { await loadNextPage() }
                                }
                            }
                        }

                        if hasNext {
                            HStack {
                                Spacer()
                                if isLoadingMore {
                                    ProgressView()
                                        .padding(.vertical, 10)
                                } else {
                                    Button("Загрузить ещё") {
                                        Task { await loadNextPage() }
                                    }
                                    .buttonStyle(GlassPillButtonStyle())
                                }
                                Spacer()
                            }
                            .padding(.top, 4)
                        }
                    }
                }
            }
            .padding(isCompactLayout ? 16 : 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 0 {
                containerWidth = newWidth
            }
        }
        .navigationTitle("")
        .toolbarTitleDisplayMode(.inline)
        .background(themeManager.colors.viewBackground.ignoresSafeArea())
        .task(id: shikimoriId) {
            await loadFirstPage(for: selectedOpinion)
        }
    }

    private var headerSummary: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Отзывы")
                    .font(isCompactLayout ? .title2.weight(.bold) : .title.weight(.bold))
                    .foregroundStyle(themeManager.colors.primaryText)
                Text(animeTitle)
                    .font(.callout)
                    .foregroundStyle(themeManager.colors.secondaryText)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if let score, score > 0 {
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "star.fill")
                            .font(.callout)
                            .foregroundStyle(.yellow)
                        Text(String(format: "%.2f", score))
                            .font(.title3.monospacedDigit().weight(.bold))
                            .foregroundStyle(themeManager.colors.primaryText)
                    }
                    if let votes, votes > 0 {
                        Text("\(votes) голосов")
                            .font(.caption)
                            .foregroundStyle(themeManager.colors.secondaryText)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .themedCard(cornerRadius: 12)
            }
        }
    }

    private var filterTabsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ReviewOpinion.allCases) { opinion in
                    let isSelected = (selectedOpinion == opinion)
                    let count = counts.count(for: opinion)
                    let tint = opinionTint(opinion)

                    Button {
                        guard selectedOpinion != opinion else { return }
                        selectedOpinion = opinion
                        Task { await loadFirstPage(for: opinion) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: opinionIcon(opinion))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(tint)
                            Text(opinion.title)
                                .font(.callout.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(themeManager.colors.primaryText)
                            Text("(\(count))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(themeManager.colors.secondaryText)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(tint.opacity(0.18))
                            }
                        }
                        .overlay {
                            if isSelected {
                                Capsule()
                                    .strokeBorder(tint.opacity(0.55), lineWidth: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(.capsule)
                    .glassEffect(themeManager.interactiveGlass, in: .capsule)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func opinionIcon(_ opinion: ReviewOpinion) -> String {
        switch opinion {
        case .all: return "text.bubble"
        case .positive: return "hand.thumbsup.fill"
        case .neutral: return "minus.circle.fill"
        case .negative: return "hand.thumbsdown.fill"
        }
    }

    private func opinionTint(_ opinion: ReviewOpinion) -> Color {
        switch opinion {
        case .all: return themeManager.colors.accent
        case .positive: return .green
        case .neutral: return .cyan
        case .negative: return .red
        }
    }

    @MainActor
    private func loadFirstPage(for opinion: ReviewOpinion) async {
        loadGeneration &+= 1
        let expectedGen = loadGeneration
        isInitialLoading = true
        isLoadingMore = false
        errorMessage = nil
        currentPage = 1

        do {
            let pageDTO = try await PythonBridge.shared.loadShikimoriReviews(
                shikimoriId: shikimoriId,
                shikimoriUrl: shikimoriUrl,
                opinion: opinion,
                page: 1
            )
            guard expectedGen == loadGeneration else { return }
            counts = pageDTO.counts
            reviews = pageDTO.reviews
            hasNext = pageDTO.hasNext
            currentPage = 1
            isInitialLoading = false
        } catch {
            guard expectedGen == loadGeneration else { return }
            isInitialLoading = false
            reviews = []
            hasNext = false
            errorMessage = "Не удалось загрузить отзывы: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func loadNextPage() async {
        guard hasNext, !isLoadingMore else { return }
        let expectedGen = loadGeneration
        let targetPage = currentPage + 1
        isLoadingMore = true

        do {
            let pageDTO = try await PythonBridge.shared.loadShikimoriReviews(
                shikimoriId: shikimoriId,
                shikimoriUrl: shikimoriUrl,
                opinion: selectedOpinion,
                page: targetPage
            )
            guard expectedGen == loadGeneration else { return }
            let existingIds = Set(reviews.map(\.id))
            let uniqueNew = pageDTO.reviews.filter { !existingIds.contains($0.id) }
            reviews.append(contentsOf: uniqueNew)
            hasNext = pageDTO.hasNext
            currentPage = targetPage
            isLoadingMore = false
        } catch {
            guard expectedGen == loadGeneration else { return }
            isLoadingMore = false
        }
    }
}

private struct ReviewCardView: View {
    let review: ShikimoriReviewDTO
    let isCompact: Bool
    let isExpanded: Bool
    let onToggleExpand: () -> Void

    @EnvironmentObject var themeManager: ThemeManager

    private var needsCollapseToggle: Bool {
        review.body.count > 420 || review.body.components(separatedBy: "\n").count > 8
    }

    private var opinionColor: Color {
        switch review.opinion {
        case "positive": return .green
        case "negative": return .red
        default: return .cyan
        }
    }

    private var opinionSymbol: String {
        switch review.opinion {
        case "positive": return "hand.thumbsup.fill"
        case "negative": return "hand.thumbsdown.fill"
        default: return "minus.circle.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                CachedPosterView(
                    posterUrl: review.avatarUrl,
                    placeholderFont: .callout
                )
                .frame(width: isCompact ? 38 : 44, height: isCompact ? 38 : 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(review.author)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(themeManager.colors.primaryText)
                                .lineLimit(1)

                            HStack(spacing: 6) {
                                Label(review.opinionLabel, systemImage: opinionSymbol)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(opinionColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule()
                                            .fill(opinionColor.opacity(0.16))
                                    )
                            }
                        }

                        if !isCompact {
                            Spacer(minLength: 8)
                            metaStatsView
                        }
                    }

                    if review.authorScore != nil || review.authorStatus != nil {
                        authorRateAndStatusRow
                    }

                    if isCompact {
                        metaStatsView
                            .padding(.top, 1)
                    }
                }
            }

            if !review.body.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(review.body)
                        .font(.body)
                        .foregroundStyle(themeManager.colors.primaryText)
                        .lineSpacing(3)
                        .lineLimit(needsCollapseToggle && !isExpanded ? 7 : nil)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if needsCollapseToggle {
                        Button(action: onToggleExpand) {
                            Text(isExpanded ? "Свернуть" : "Развернуть")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(themeManager.colors.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(isCompact ? 14 : 16)
        .themedCard(cornerRadius: 16)
    }

    private var authorRateAndStatusRow: some View {
        FlowLayout(horizontalSpacing: 8, verticalSpacing: 4) {
            Text("В списке у автора:")
                .font(.caption)
                .foregroundStyle(themeManager.colors.secondaryText)

            if let score = review.authorScore, score > 0 {
                StarRatingView(
                    scoreOutOfTen: Double(score),
                    starFont: .caption2,
                    activeColor: themeManager.colors.accent
                )
            }

            if let status = review.authorStatus, !status.isEmpty {
                let badgeColor = statusBadgeColor(for: review.authorStatusKey)
                HStack(spacing: 4) {
                    Image(systemName: statusBadgeSymbol(for: review.authorStatusKey))
                        .font(.caption2.weight(.bold))
                    Text(status)
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(badgeColor.opacity(0.16))
                )
            }
        }
    }

    private var metaStatsView: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(themeManager.colors.secondaryText)
                Text("\(review.votesFor)+")
                    .foregroundStyle(.green)
                Text("/")
                    .foregroundStyle(themeManager.colors.secondaryText)
                Text("\(review.votesAgainst)-")
                    .foregroundStyle(.red)
            }
            .font(.caption.monospacedDigit().weight(.medium))

            if review.commentsCount > 0 {
                Label("\(review.commentsCount)", systemImage: "bubble.right.fill")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(themeManager.colors.secondaryText)
            }

            if !review.createdAt.isEmpty {
                Text(review.createdAt)
                    .font(.caption)
                    .foregroundStyle(themeManager.colors.secondaryText)
            }
        }
    }

    private func statusBadgeColor(for key: String?) -> Color {
        switch key {
        case "completed": return .green
        case "watching", "rewatching": return .blue
        case "dropped": return .red
        case "on_hold": return .orange
        default: return themeManager.colors.secondaryText
        }
    }

    private func statusBadgeSymbol(for key: String?) -> String {
        switch key {
        case "completed": return "checkmark"
        case "watching", "rewatching": return "play.fill"
        case "dropped": return "xmark"
        case "on_hold": return "pause.fill"
        default: return "bookmark"
        }
    }
}
