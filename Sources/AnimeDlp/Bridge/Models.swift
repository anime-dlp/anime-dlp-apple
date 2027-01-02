import Foundation

struct LibraryCredit: Codable, Hashable, Identifiable {
    var id: String { name }
    let name: String
    let url: String
    let purpose: String
}

struct AppMetadataDTO: Codable {
    let appName: String
    let appId: String
    let version: String
    let appTitle: String
    let summary: String
    let developer: String
    let website: String
    let issueUrl: String
    let licenseName: String
    let licenseUrl: String
    let libraries: [LibraryCredit]
    let defaultDownloadDir: String
    let headers: [String: String]
    let genres: [String]

    enum CodingKeys: String, CodingKey {
        case appName = "app_name"
        case appId = "app_id"
        case version
        case appTitle = "app_title"
        case summary
        case developer
        case website
        case issueUrl = "issue_url"
        case licenseName = "license_name"
        case licenseUrl = "license_url"
        case libraries
        case defaultDownloadDir = "default_download_dir"
        case headers
        case genres
    }
}

struct AnimeItem: Codable, Hashable, Identifiable {
    let id: String
    let shikimoriId: String?
    let title: String
    let titleOrig: String?
    let year: Int?
    let typeLabel: String
    let posterUrl: String?
    let shikimoriUrl: String?
    var isFullyWatched: Bool
    var watchStatus: String
    let rawItemJson: String

    enum CodingKeys: String, CodingKey {
        case id
        case shikimoriId = "shikimori_id"
        case title
        case titleOrig = "title_orig"
        case year
        case typeLabel = "type_label"
        case posterUrl = "poster_url"
        case shikimoriUrl = "shikimori_url"
        case isFullyWatched = "is_fully_watched"
        case watchStatus = "watch_status"
        case rawItemJson = "raw_item_json"
    }

    init(
        id: String,
        shikimoriId: String?,
        title: String,
        titleOrig: String?,
        year: Int?,
        typeLabel: String,
        posterUrl: String?,
        shikimoriUrl: String? = nil,
        isFullyWatched: Bool,
        watchStatus: String,
        rawItemJson: String
    ) {
        self.id = id
        self.shikimoriId = shikimoriId
        self.title = title
        self.titleOrig = titleOrig
        self.year = year
        self.typeLabel = typeLabel
        self.posterUrl = posterUrl
        self.shikimoriUrl = shikimoriUrl
        self.isFullyWatched = isFullyWatched
        self.watchStatus = watchStatus
        self.rawItemJson = rawItemJson
    }

    var resolvedShikimoriURL: URL? {
        if let shikimoriUrl, !shikimoriUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let url = URL(string: shikimoriUrl.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return url
        }
        if let shikimoriId {
            let trimmed = shikimoriId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let slug = trimmed.hasPrefix("z") ? trimmed : "z\(trimmed)"
                return URL(string: "https://shikimori.one/animes/\(slug)")
            }
        }
        return nil
    }

    var searchSubtitle: String {
        if let year, year > 0, !typeLabel.isEmpty {
            return "\(year) · \(typeLabel)"
        } else if let year, year > 0 {
            return "\(year)"
        }
        return typeLabel
    }
}

struct CatalogPageDTO: Codable {
    let items: [AnimeItem]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }
}

struct GenrePosterDTO: Codable, Identifiable, Hashable {
    var id: String { genre }
    let genre: String
    let posterB64: String

    enum CodingKeys: String, CodingKey {
        case genre
        case posterB64 = "poster_b64"
    }
}

struct FavoriteGroupDTO: Codable, Identifiable {
    var id: String { status }
    let status: String
    let items: [AnimeItem]
}

struct FavoritesGroupedDTO: Codable {
    let totalCount: Int
    let groups: [FavoriteGroupDTO]

    enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case groups
    }
}

struct DetailRowDTO: Codable, Hashable, Identifiable {
    var id: String { label }
    let label: String
    let value: String
}

struct TranslationOptionDTO: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let type: String
    let firstEpisode: Int
    let lastEpisode: Int
    let rawJson: String

    var displayTitle: String {
        "\(type) — \(name)"
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case firstEpisode = "first_episode"
        case lastEpisode = "last_episode"
        case rawJson = "raw_json"
    }
}

struct WatchStateDTO: Codable, Hashable {
    let watchedEpisodes: [Int]
    let positions: [String: Double]
    let formattedPositions: [String: String]
    let isFullyWatched: Bool

    var watchedSet: Set<Int> {
        Set(watchedEpisodes)
    }

    enum CodingKeys: String, CodingKey {
        case watchedEpisodes = "watched_episodes"
        case positions
        case formattedPositions = "formatted_positions"
        case isFullyWatched = "is_fully_watched"
    }
}

struct AnimeDetailsDTO: Codable {
    let shikimoriId: String
    let title: String
    let titleOrig: String?
    let description: String?
    let genres: [String]
    let detailRows: [DetailRowDTO]
    let score: Double?
    let votes: Int?
    let posterUrl: String?
    let shikimoriUrl: String?
    let duration: Int?
    var isFavorite: Bool
    let isMovie: Bool
    let seriesCount: Int
    let translations: [TranslationOptionDTO]
    let selectedTranslationIndex: Int
    var watchState: WatchStateDTO
    let rawItemJson: String

    enum CodingKeys: String, CodingKey {
        case shikimoriId = "shikimori_id"
        case title
        case titleOrig = "title_orig"
        case description
        case genres
        case detailRows = "detail_rows"
        case score
        case votes
        case posterUrl = "poster_url"
        case shikimoriUrl = "shikimori_url"
        case duration
        case isFavorite = "is_favorite"
        case isMovie = "is_movie"
        case seriesCount = "series_count"
        case translations
        case selectedTranslationIndex = "selected_translation_index"
        case watchState = "watch_state"
        case rawItemJson = "raw_item_json"
    }

    var preferredTranslation: TranslationOptionDTO? {
        translation(at: selectedTranslationIndex) ?? translations.first
    }

    func translation(at index: Int) -> TranslationOptionDTO? {
        guard !translations.isEmpty, index >= 0, index < translations.count else {
            return nil
        }
        return translations[index]
    }

    func activeEpisodeRange(for translation: TranslationOptionDTO?) -> ClosedRange<Int> {
        guard !isMovie, seriesCount > 0 else { return 0...0 }
        if let t = translation {
            let first = max(1, min(t.firstEpisode, seriesCount))
            let last = max(first, min(t.lastEpisode, seriesCount))
            return first...last
        }
        return 1...seriesCount
    }

    func resumeEpisode(for translation: TranslationOptionDTO?) -> Int {
        if isMovie || seriesCount <= 0 { return 0 }
        let range = activeEpisodeRange(for: translation)
        let watched = watchState.watchedSet
        if let pausedEp = range.first(where: {
            !watched.contains($0) && (watchState.positions[String($0)] ?? 0) >= 1.0
        }) {
            return pausedEp
        }
        if let nextUnwatched = range.first(where: { !watched.contains($0) }) {
            return nextUnwatched
        }
        return range.lowerBound
    }

    func allDownloadEpisodes(for translation: TranslationOptionDTO?) -> [Int] {
        if isMovie || seriesCount <= 0 { return [0] }
        return Array(activeEpisodeRange(for: translation))
    }

    func toEnrichedAnimeItem(fallback: AnimeItem) -> AnimeItem {
        AnimeItem(
            id: shikimoriId,
            shikimoriId: shikimoriId,
            title: title,
            titleOrig: titleOrig,
            year: fallback.year,
            typeLabel: fallback.typeLabel,
            posterUrl: posterUrl,
            shikimoriUrl: shikimoriUrl ?? fallback.shikimoriUrl,
            isFullyWatched: watchState.isFullyWatched,
            watchStatus: fallback.watchStatus,
            rawItemJson: rawItemJson
        )
    }
}

struct RelatedAnimeDTO: Codable, Hashable, Identifiable {
    let id: String
    let shikimoriId: String?
    let title: String
    let badge: String
    let pictureUrl: String?
    let url: String
    let rawItemJson: String

    enum CodingKeys: String, CodingKey {
        case id
        case shikimoriId = "shikimori_id"
        case title
        case badge
        case pictureUrl = "picture_url"
        case url
        case rawItemJson = "raw_item_json"
    }

    func toAnimeItem() -> AnimeItem {
        AnimeItem(
            id: shikimoriId ?? id,
            shikimoriId: shikimoriId,
            title: title,
            titleOrig: nil,
            year: nil,
            typeLabel: badge,
            posterUrl: pictureUrl,
            isFullyWatched: false,
            watchStatus: "Не начато",
            rawItemJson: rawItemJson
        )
    }
}

struct SettingsDTO: Codable, Equatable {
    var theme: String
    var palette: String
    var downloadDir: String
    var askDownloadFolder: Bool
    var clipsAutoAdvance: Bool
    var clipsPrefetch: Bool

    init(
        theme: String,
        palette: String,
        downloadDir: String,
        askDownloadFolder: Bool,
        clipsAutoAdvance: Bool = true,
        clipsPrefetch: Bool = true
    ) {
        self.theme = theme
        self.palette = palette
        self.downloadDir = downloadDir
        self.askDownloadFolder = askDownloadFolder
        self.clipsAutoAdvance = clipsAutoAdvance
        self.clipsPrefetch = clipsPrefetch
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.theme = try container.decode(String.self, forKey: .theme)
        self.palette = try container.decode(String.self, forKey: .palette)
        self.downloadDir = try container.decode(String.self, forKey: .downloadDir)
        self.askDownloadFolder = try container.decode(Bool.self, forKey: .askDownloadFolder)
        self.clipsAutoAdvance = try container.decodeIfPresent(Bool.self, forKey: .clipsAutoAdvance) ?? true
        self.clipsPrefetch = try container.decodeIfPresent(Bool.self, forKey: .clipsPrefetch) ?? true
    }

    enum CodingKeys: String, CodingKey {
        case theme
        case palette
        case downloadDir = "download_dir"
        case askDownloadFolder = "ask_download_folder"
        case clipsAutoAdvance = "clips_auto_advance"
        case clipsPrefetch = "clips_prefetch"
    }
}

struct ShortsPrefetchStatusDTO: Codable {
    let readyCount: Int
    let infoPrefetchIdle: Bool

    enum CodingKeys: String, CodingKey {
        case readyCount = "ready_count"
        case infoPrefetchIdle = "info_prefetch_idle"
    }
}

struct ImportBackupResultDTO: Codable {
    let ok: Bool
    let settings: SettingsDTO
}

struct DownloadEventDTO: Codable {
    let type: String
    let filename: String?
    let filepath: String?
    let index: Int?
    let total: Int?
    let quality: Int?
    let downloaded: Int?
    let fraction: Double?
    let statusText: String?
    let message: String?
    let title: String?
    let description: String?
    let cancelled: Bool?
    let hasFailures: Bool?
    let topError: String?
    let donePaths: [String]?

    enum CodingKeys: String, CodingKey {
        case type
        case filename
        case filepath
        case index
        case total
        case quality
        case downloaded
        case fraction
        case statusText = "status_text"
        case message
        case title
        case description
        case cancelled
        case hasFailures = "has_failures"
        case topError = "top_error"
        case donePaths = "done_paths"
    }
}

struct PlaybackSessionInitDTO: Codable {
    let playerId: Int
    let episodes: [Int]

    enum CodingKeys: String, CodingKey {
        case playerId = "player_id"
        case episodes
    }
}

struct ResolvedEpisodeDTO: Codable {
    let episode: Int
    let qualities: [Int]
    let pickedQuality: Int
    let streamUrl: String
    let hlsUrl: String
    let supportsMp4: Bool
    let streamUrls: [String: String]
    let hlsUrls: [String: String]
    let skipSegments: [[Int]]
    let savedPosition: Double
    let previousEpisode: Int?
    let nextEpisode: Int?

    enum CodingKeys: String, CodingKey {
        case episode
        case qualities
        case pickedQuality = "picked_quality"
        case streamUrl = "stream_url"
        case hlsUrl = "hls_url"
        case supportsMp4 = "supports_mp4"
        case streamUrls = "stream_urls"
        case hlsUrls = "hls_urls"
        case skipSegments = "skip_segments"
        case savedPosition = "saved_position"
        case previousEpisode = "previous_episode"
        case nextEpisode = "next_episode"
    }
}

// MARK: - Shikimori Reviews

enum ReviewOpinion: String, CaseIterable, Identifiable, Hashable {
    case all
    case positive
    case neutral
    case negative

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Все отзывы"
        case .positive: return "Положительные"
        case .neutral: return "Нейтральные"
        case .negative: return "Отрицательные"
        }
    }
}

struct ShikimoriReviewCountsDTO: Codable, Hashable {
    let all: Int
    let positive: Int
    let neutral: Int
    let negative: Int

    func count(for opinion: ReviewOpinion) -> Int {
        switch opinion {
        case .all: return all
        case .positive: return positive
        case .neutral: return neutral
        case .negative: return negative
        }
    }
}

struct ShikimoriReviewDTO: Codable, Hashable, Identifiable {
    let id: String
    let author: String
    let avatarUrl: String?
    let opinion: String
    let opinionLabel: String
    let authorScore: Int?
    let authorStatus: String?
    let authorStatusKey: String?
    let votesFor: Int
    let votesAgainst: Int
    let commentsCount: Int
    let createdAt: String
    let createdAtIso: String
    let body: String

    enum CodingKeys: String, CodingKey {
        case id
        case author
        case avatarUrl = "avatar_url"
        case opinion
        case opinionLabel = "opinion_label"
        case authorScore = "author_score"
        case authorStatus = "author_status"
        case authorStatusKey = "author_status_key"
        case votesFor = "votes_for"
        case votesAgainst = "votes_against"
        case commentsCount = "comments_count"
        case createdAt = "created_at"
        case createdAtIso = "created_at_iso"
        case body
    }
}

struct ShikimoriReviewsPageDTO: Codable {
    let counts: ShikimoriReviewCountsDTO
    let opinion: String
    let page: Int
    let hasNext: Bool
    let reviews: [ShikimoriReviewDTO]

    enum CodingKeys: String, CodingKey {
        case counts
        case opinion
        case page
        case hasNext = "has_next"
        case reviews
    }
}

// MARK: - Shikimori Comments (Topic discussions)

struct ShikimoriTopicMetaDTO: Codable, Hashable {
    let topicId: Int?
    let commentsCount: Int?

    enum CodingKeys: String, CodingKey {
        case topicId = "topic_id"
        case commentsCount = "comments_count"
    }
}

struct ShikimoriCommentDTO: Codable, Hashable, Identifiable {
    let id: String
    let author: String
    let avatarUrl: String?
    let createdAt: String
    let createdAtIso: String
    let body: String
    let isOfftopic: Bool
    let isSummary: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case author
        case avatarUrl = "avatar_url"
        case createdAt = "created_at"
        case createdAtIso = "created_at_iso"
        case body
        case isOfftopic = "is_offtopic"
        case isSummary = "is_summary"
    }
}

struct ShikimoriCommentsPageDTO: Codable {
    let topicId: Int?
    let totalCount: Int?
    let page: Int
    let hasNext: Bool
    let comments: [ShikimoriCommentDTO]

    enum CodingKeys: String, CodingKey {
        case topicId = "topic_id"
        case totalCount = "total_count"
        case page
        case hasNext = "has_next"
        case comments
    }
}

// MARK: - Clips (Shorts)

struct ShortsSessionInitDTO: Codable {
    let sessionId: Int

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
    }
}

struct ShortsClipDTO: Codable, Hashable, Identifiable {
    var id: String { clipId }
    let clipId: String
    let shikimoriId: String
    let title: String
    let titleOrig: String?
    let year: Int?
    let score: Double?
    let status: String
    let kind: String
    let genres: [String]
    let studios: [String]
    let relatedCount: Int
    let posterUrl: String?
    let shikimoriUrl: String?
    let episode: Int
    let seriesCount: Int
    let translationId: String
    let translationName: String
    let translationType: String
    let translationRawJson: String
    let qualities: [Int]
    let pickedQuality: Int
    let streamUrl: String
    let hlsUrl: String
    let supportsMp4: Bool
    let streamUrls: [String: String]
    let hlsUrls: [String: String]
    let startSec: Int
    let endSec: Int
    let clipDuration: Int
    let estEpisodeDuration: Int
    let skipSegments: [[Int]]
    var reaction: String?
    var isFavorite: Bool
    let rawItemJson: String

    enum CodingKeys: String, CodingKey {
        case clipId = "clip_id"
        case shikimoriId = "shikimori_id"
        case title
        case titleOrig = "title_orig"
        case year
        case score
        case status
        case kind
        case genres
        case studios
        case relatedCount = "related_count"
        case posterUrl = "poster_url"
        case shikimoriUrl = "shikimori_url"
        case episode
        case seriesCount = "series_count"
        case translationId = "translation_id"
        case translationName = "translation_name"
        case translationType = "translation_type"
        case translationRawJson = "translation_raw_json"
        case qualities
        case pickedQuality = "picked_quality"
        case streamUrl = "stream_url"
        case hlsUrl = "hls_url"
        case supportsMp4 = "supports_mp4"
        case streamUrls = "stream_urls"
        case hlsUrls = "hls_urls"
        case startSec = "start_sec"
        case endSec = "end_sec"
        case clipDuration = "clip_duration"
        case estEpisodeDuration = "est_episode_duration"
        case skipSegments = "skip_segments"
        case reaction
        case isFavorite = "is_favorite"
        case rawItemJson = "raw_item_json"
    }

    var isMovie: Bool {
        kind == "movie" || episode == 0
    }

    var episodeLabel: String {
        isMovie ? "Фильм" : "Серия \(episode)"
    }

    var lowestQuality: Int {
        qualities.min() ?? pickedQuality
    }

    func bestQuality(upTo preferred: Int) -> Int {
        let candidates = qualities.filter { $0 <= preferred }
        return candidates.max() ?? lowestQuality
    }

    var resolvedShikimoriURL: URL? {
        if let shikimoriUrl, !shikimoriUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let url = URL(string: shikimoriUrl.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return url
        }
        let trimmed = shikimoriId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let slug = trimmed.hasPrefix("z") ? trimmed : "z\(trimmed)"
        return URL(string: "https://shikimori.io/animes/\(slug)")
    }

    func toAnimeItem() -> AnimeItem {
        let typeLabel: String
        switch kind.lowercased() {
        case "movie": typeLabel = "Фильм"
        case "ova": typeLabel = "OVA"
        case "ona": typeLabel = "ONA"
        case "special": typeLabel = "Спешл"
        default: typeLabel = "Сериал"
        }
        return AnimeItem(
            id: shikimoriId,
            shikimoriId: shikimoriId,
            title: title,
            titleOrig: titleOrig,
            year: year,
            typeLabel: typeLabel,
            posterUrl: posterUrl,
            shikimoriUrl: shikimoriUrl,
            isFullyWatched: false,
            watchStatus: "Не начато",
            rawItemJson: rawItemJson
        )
    }
}

struct ShortsFeedbackResultDTO: Codable {
    let ok: Bool
    let reaction: String?
}

// MARK: - Navigation Routes

enum AppRoute: Hashable {
    case genre(String)
    case details(AnimeItem)
    case animeClips(item: AnimeItem, translation: TranslationOptionDTO?)
    case reviews(title: String, shikimoriId: String, shikimoriUrl: String?, score: Double?, votes: Int?)
    case download(item: AnimeItem, translationId: String, episodes: [Int], downloadDir: String)
    case player(item: AnimeItem, translation: TranslationOptionDTO, seriesCount: Int, episode: Int)
}
