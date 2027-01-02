import SwiftUI

struct ShortsCommentsSheetView: View {
    let animeTitle: String
    let shikimoriId: String
    let shikimoriUrl: String?
    var onTotalCountLoaded: ((Int) -> Void)?

    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var comments: [ShikimoriCommentDTO] = []
    @State private var totalCount: Int?
    @State private var currentPage: Int = 1
    @State private var hasNext: Bool = false
    @State private var isInitialLoading: Bool = true
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?
    @State private var loadGeneration: Int = 0

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Комментарии")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(themeManager.colors.primaryText)
                        if let totalCount, totalCount > 0 {
                            Text(formatCompactCount(totalCount))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(themeManager.colors.secondaryText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                    }
                    Text(animeTitle)
                        .font(.caption)
                        .foregroundStyle(themeManager.colors.secondaryText)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    Task { await loadFirstPage(forceRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(themeManager.colors.primaryText)
                        .frame(width: 30, height: 30)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(themeManager.interactiveGlass, in: .circle)
                .disabled(isInitialLoading)
                .help("Обновить комментарии")

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(themeManager.colors.primaryText)
                        .frame(width: 30, height: 30)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(themeManager.interactiveGlass, in: .circle)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            Group {
                if isInitialLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Загрузка комментариев с Shikimori…")
                            .font(.callout)
                            .foregroundStyle(themeManager.colors.secondaryText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, comments.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 32))
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(themeManager.colors.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Повторить") {
                            Task { await loadFirstPage(forceRefresh: true) }
                        }
                        .buttonStyle(GlassPillButtonStyle())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if comments.isEmpty {
                    ContentUnavailableView(
                        "Комментариев пока нет",
                        systemImage: "text.bubble",
                        description: Text("В обсуждении этого аниме на Shikimori ещё нет сообщений.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(comments) { comment in
                                CommentRowView(comment: comment)
                                    .onAppear {
                                        if comment.id == comments.last?.id, hasNext, !isLoadingMore {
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
                                .padding(.vertical, 6)
                            }
                        }
                        .padding(14)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 540, idealHeight: 640)
        #endif
        .background(themeManager.colors.windowBackground)
        .task(id: shikimoriId) {
            await loadFirstPage(forceRefresh: false)
        }
    }

    @MainActor
    private func loadFirstPage(forceRefresh: Bool) async {
        loadGeneration &+= 1
        let gen = loadGeneration
        isInitialLoading = true
        isLoadingMore = false
        errorMessage = nil
        currentPage = 1

        do {
            let page = try await PythonBridge.shared.loadShikimoriComments(
                shikimoriId: shikimoriId,
                shikimoriUrl: shikimoriUrl,
                page: 1,
                limit: 20,
                forceRefresh: forceRefresh
            )
            guard gen == loadGeneration else { return }
            comments = page.comments
            totalCount = page.totalCount
            hasNext = page.hasNext
            currentPage = 1
            isInitialLoading = false
            if let cnt = page.totalCount {
                onTotalCountLoaded?(cnt)
            }
        } catch {
            guard gen == loadGeneration else { return }
            isInitialLoading = false
            errorMessage = "Не удалось загрузить комментарии: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func loadNextPage() async {
        guard hasNext, !isLoadingMore else { return }
        let gen = loadGeneration
        let targetPage = currentPage + 1
        isLoadingMore = true

        do {
            let page = try await PythonBridge.shared.loadShikimoriComments(
                shikimoriId: shikimoriId,
                shikimoriUrl: shikimoriUrl,
                page: targetPage,
                limit: 20,
                forceRefresh: false
            )
            guard gen == loadGeneration else { return }
            let existing = Set(comments.map(\.id))
            let uniqueNew = page.comments.filter { !existing.contains($0.id) }
            comments.append(contentsOf: uniqueNew)
            hasNext = page.hasNext
            currentPage = targetPage
            if let cnt = page.totalCount {
                totalCount = cnt
                onTotalCountLoaded?(cnt)
            }
            isLoadingMore = false
        } catch {
            guard gen == loadGeneration else { return }
            isLoadingMore = false
        }
    }

    private func formatCompactCount(_ count: Int) -> String {
        if count >= 1000 {
            let val = Double(count) / 1000.0
            return String(format: "%.1fK", val)
        }
        return "\(count)"
    }
}

private struct CommentSegment: Identifiable {
    let id: Int
    let text: String
    let isSpoiler: Bool
}

private func parseCommentSegments(_ body: String) -> [CommentSegment] {
    let marker = "[Спойлер:"
    var segments: [CommentSegment] = []
    var cursor = body.startIndex
    var nextId = 0

    while cursor < body.endIndex {
        guard let startRange = body.range(of: marker, range: cursor..<body.endIndex) else {
            let rest = String(body[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty {
                segments.append(CommentSegment(id: nextId, text: rest, isSpoiler: false))
                nextId += 1
            }
            break
        }

        let before = String(body[cursor..<startRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !before.isEmpty {
            segments.append(CommentSegment(id: nextId, text: before, isSpoiler: false))
            nextId += 1
        }

        var depth = 1
        var idx = startRange.upperBound
        while idx < body.endIndex && depth > 0 {
            let ch = body[idx]
            if ch == "[" { depth += 1 }
            else if ch == "]" { depth -= 1 }
            idx = body.index(after: idx)
        }
        let endIdx = depth == 0 ? body.index(before: idx) : body.endIndex
        let inner = String(body[startRange.upperBound..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !inner.isEmpty {
            segments.append(CommentSegment(id: nextId, text: inner, isSpoiler: true))
            nextId += 1
        }
        cursor = idx
    }
    return segments
}

private struct CommentRowView: View {
    let comment: ShikimoriCommentDTO
    @EnvironmentObject var themeManager: ThemeManager
    @State private var revealedSpoilers: Set<Int> = []
    @State private var isExpanded: Bool = false

    private var segments: [CommentSegment] {
        parseCommentSegments(comment.body)
    }

    private var needsCollapse: Bool {
        comment.body.count > 380 || comment.body.components(separatedBy: "\n").count > 8
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CachedPosterView(
                posterUrl: comment.avatarUrl,
                placeholderFont: .caption
            )
            .frame(width: 34, height: 34)
            .clipShape(Circle())
            .overlay(
                Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(comment.author)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(themeManager.colors.primaryText)
                        .lineLimit(1)

                    if !comment.createdAt.isEmpty {
                        Text(comment.createdAt)
                            .font(.caption2)
                            .foregroundStyle(themeManager.colors.secondaryText)
                    }

                    if comment.isOfftopic {
                        Text("Оффтоп")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(segments) { seg in
                        if seg.isSpoiler {
                            let shown = revealedSpoilers.contains(seg.id)
                            if shown {
                                Text(seg.text)
                                    .font(.callout)
                                    .foregroundStyle(themeManager.colors.primaryText)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.primary.opacity(0.06))
                                    )
                                    .textSelection(.enabled)
                                    .onTapGesture {
                                        revealedSpoilers.remove(seg.id)
                                    }
                            } else {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        _ = revealedSpoilers.insert(seg.id)
                                    }
                                } label: {
                                    Label("Показать спойлер", systemImage: "eye.slash")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(themeManager.colors.accent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(themeManager.colors.accent.opacity(0.14))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Text(seg.text)
                                .font(.callout)
                                .foregroundStyle(themeManager.colors.primaryText)
                                .lineSpacing(2)
                                .lineLimit(needsCollapse && !isExpanded ? 6 : nil)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if needsCollapse {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isExpanded.toggle()
                            }
                        } label: {
                            Text(isExpanded ? "Свернуть" : "Развернуть")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(themeManager.colors.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .themedCard(cornerRadius: 14)
        .opacity(comment.isOfftopic ? 0.8 : 1.0)
    }
}
