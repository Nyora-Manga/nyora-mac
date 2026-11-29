import Foundation

/// Decoded shapes that mirror what NyoraRestServer encodes.
/// Property names match the Kotlin field names so default JSON decoding works.

struct HelperSourcesResponse: Decodable {
    let sources: [HelperSource]
}

struct HelperSourceResponse: Decodable {
    let source: HelperSource
}

struct HelperSource: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let lang: String
    let baseUrl: String
    let packageName: String
    let sourceCodeUrl: String
    let iconUrl: String
    let version: String
    let versionCode: Int
    let isInstalled: Bool
    let isPinned: Bool
    let isNsfw: Bool
    let isObsolete: Bool
    let engine: String
    let contentType: String
    let notes: String
    let localPath: String
    let installedAt: Int
    let canUninstall: Bool
}

struct HelperBrowseResponse: Decodable {
    let entries: [HelperManga]
    let hasNextPage: Bool
}

struct HelperDetailsResponse: Decodable {
    var manga: HelperManga
    let chapters: [HelperChapter]
}

struct HelperPagesResponse: Decodable {
    let pages: [HelperImagePage]
}

struct HelperManga: Decodable, Identifiable, Hashable {
    let id: String
    var title: String
    let altTitles: [String]
    let url: String
    let publicUrl: String
    let rating: Float
    let isNsfw: Bool
    var coverUrl: String
    let largeCoverUrl: String?
    let authors: [String]
    let description: String
    let tags: [HelperTag]
    let chapters: [HelperChapter]
    let unread: Int
    let progress: Float
    /// Which source this manga was saved from (present in library payloads).
    var source: HelperMangaSourceRef? = nil

    /// The "openable" source id (matches an installed `SourceSummary.id`, e.g.
    /// "parser:ASURASCANS") this manga belongs to — so a favourite opens in the
    /// source it was actually saved from, not whatever is selected in Explore.
    var resolvedSourceId: String? { source?.openableId }

    func resolvedSourceID(availableSourceIDs: Set<String>) -> String? {
        source?.resolvedOpenableID(availableSourceIDs: availableSourceIDs)
    }
}

/// The `MangaSourceRef` the engine tags every manga with (Parser/Script/Mihon/Local).
struct HelperMangaSourceRef: Decodable, Hashable {
    let type: String
    let name: String
    var sourceId: Int64? = nil

    /// Convert to the installed-source id format (`openableHistorySourceId`).
    var openableId: String? {
        if type.hasSuffix(".Parser") { return "parser:\(name)" }
        if type.hasSuffix(".Script") {
            // DataDriven manga refs are encoded as Script(name = "data:<catalogue-id>").
            // That name is already the helper's complete source identity.
            if name.lowercased().hasPrefix("data:") { return name }
            return "script:\(name)"
        }
        if type.hasSuffix(".Mihon") { return sourceId.map { "mihon:\($0)" } }
        if type.hasSuffix(".Local") { return "local:" }
        return nil
    }

    /// Resolves a saved source ref against the source ids currently exposed by the helper.
    /// Legacy Parser refs are allowed one conservative compatibility mapping: an exact,
    /// case-insensitive suffix match to a single `data:` source.
    func resolvedOpenableID(availableSourceIDs: Set<String>) -> String? {
        guard let openableId else { return nil }

        let exactMatches = availableSourceIDs.filter {
            $0.caseInsensitiveCompare(openableId) == .orderedSame
        }
        if exactMatches.count == 1 { return exactMatches.first }

        guard type.hasSuffix(".Parser") else { return nil }
        let dataDrivenMatches = availableSourceIDs.filter { sourceID in
            guard sourceID.lowercased().hasPrefix("data:") else { return false }
            let suffix = String(sourceID.dropFirst("data:".count))
            return suffix.caseInsensitiveCompare(name) == .orderedSame
        }
        return dataDrivenMatches.count == 1 ? dataDrivenMatches.first : nil
    }
}

struct HelperChapter: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let number: Float
    let volume: Int
    let url: String
    let scanlator: String?
    let uploadDate: Int
    let branch: String?
    let pages: [HelperImagePage]
    let index: Int
}

struct HelperImagePage: Decodable, Hashable {
    let url: String
    let headers: [String: String]
}

struct HelperTag: Decodable, Hashable {
    let key: String
    let title: String
}

struct HelperError: Decodable, LocalizedError {
    let error: String
    var errorDescription: String? { error }

    /// The helper signals a Cloudflare JS challenge as "Cloudflare challenge: <host>".
    /// Returns the host so the app can solve it in a WebView and push the clearance back.
    var cloudflareHost: String? {
        let marker = "Cloudflare challenge: "
        guard error.hasPrefix(marker) else { return nil }
        let host = error.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        return host.isEmpty ? nil : host
    }
}

struct HelperCatalogResponse: Decodable {
    let entries: [HelperCatalogEntry]
}

struct HelperCatalogEntry: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let lang: String
    let engine: String
    let contentType: String
    let isBroken: Bool
    let isInstalled: Bool
    /// Whether the source is adult-only. Emitted by `/sources/catalog`; decoded
    /// defensively so an older helper that omits it still yields `false` rather
    /// than failing the whole catalog decode. Drives the onboarding 18+ filter.
    let isNsfw: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, lang, engine, contentType, isBroken, isInstalled, isNsfw
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        lang = try c.decode(String.self, forKey: .lang)
        engine = try c.decode(String.self, forKey: .engine)
        contentType = try c.decode(String.self, forKey: .contentType)
        isBroken = (try? c.decode(Bool.self, forKey: .isBroken)) ?? false
        isInstalled = (try? c.decode(Bool.self, forKey: .isInstalled)) ?? false
        isNsfw = (try? c.decode(Bool.self, forKey: .isNsfw)) ?? false
    }

    /// Memberwise init so a curated `isInstalled` overlay can produce a copy (the type has
    /// only a custom `Decodable` init otherwise).
    init(id: String, name: String, lang: String, engine: String, contentType: String,
         isBroken: Bool, isInstalled: Bool, isNsfw: Bool) {
        self.id = id; self.name = name; self.lang = lang; self.engine = engine
        self.contentType = contentType; self.isBroken = isBroken
        self.isInstalled = isInstalled; self.isNsfw = isNsfw
    }

    func withInstalled(_ flag: Bool) -> HelperCatalogEntry {
        HelperCatalogEntry(id: id, name: name, lang: lang, engine: engine, contentType: contentType,
                           isBroken: isBroken, isInstalled: flag, isNsfw: isNsfw)
    }
}

struct HelperHistoryResponse: Decodable {
    let entries: [HelperHistoryRow]
}

struct HelperHistoryRow: Decodable, Identifiable, Hashable {
    let mangaId: String
    let mangaUrl: String
    let mangaTitle: String
    let mangaCoverUrl: String
    let sourceId: String
    let sourceName: String
    let chapterId: String
    let chapterTitle: String
    let page: Int
    let percent: Float
    let updatedAt: Int64
    var id: String { mangaId + "/" + chapterId }
}

struct HelperFavouritesResponse: Decodable {
    let entries: [HelperManga]
}

struct HelperFavouritedResponse: Decodable {
    let favourited: Bool
}

struct HelperBookmarksResponse: Decodable {
    let entries: [HelperBookmark]
}

struct HelperBookmark: Decodable, Identifiable, Hashable {
    let id: Int64
    let mangaId: String
    let mangaTitle: String
    let mangaCoverUrl: String
    let chapterId: String
    let chapterTitle: String
    let page: Int
    let note: String
    let createdAt: Int64
}

struct HelperBookmarkedResponse: Decodable {
    let bookmarked: Bool
}

struct HelperUpdatesResponse: Decodable {
    let entries: [HelperUpdate]
}

struct HelperUpdate: Decodable, Identifiable, Hashable {
    let mangaId: String
    let mangaTitle: String
    let mangaCoverUrl: String
    let sourceId: String
    let newChapters: Int
    let totalChapters: Int
    let latestChapterTitle: String
    let lastSyncedAt: Int64
    var id: String { mangaId }
}

struct HelperUpdatesRefreshResult: Decodable {
    let checked: Int
    let withNew: Int
}

struct HelperLocalScanResponse: Decodable {
    let entries: [HelperLocalCbz]
}

struct HelperLocalCbz: Decodable, Identifiable, Hashable {
    let path: String
    let name: String
    let sizeBytes: Int64
    var id: String { path }
}

struct HelperLocalChapter: Decodable {
    let name: String
    let pageCount: Int
    let pageUrls: [String]
}

// MARK: - Categories

struct HelperCategoriesResponse: Decodable {
    let categories: [HelperCategory]
}

struct HelperCategory: Decodable, Identifiable, Hashable {
    let id: Int64
    let title: String
    let mangaCount: Int
}

// MARK: - Per-manga prefs

struct HelperMangaPrefs: Decodable {
    var mangaId: String?
    var readerMode: String?
    var brightness: Double?
    var contrast: Double?
    var saturation: Double?
    var hue: Double?
    var palette: String?
    var present: Bool
}

// MARK: - Downloads

struct HelperDownloadsResponse: Decodable { let entries: [HelperDownload] }
struct HelperDownloadResponse: Decodable { let entry: HelperDownload }

struct HelperDownloadSettings: Decodable, Hashable {
    let maxConcurrentDownloads: Int
    let format: String   // AUTO | FOLDER | CBZ | ZIP
}
struct HelperDownloadSettingsResponse: Decodable { let settings: HelperDownloadSettings }

struct HelperDownload: Decodable, Identifiable, Hashable {
    let id: String
    let sourceId: String
    let mangaTitle: String
    let chapterTitle: String
    let chapterUrl: String
    let totalPages: Int
    let completedPages: Int
    let failedPages: Int
    let status: String
    let filePath: String?
    let error: String?
    let startedAt: Int64
    let finishedAt: Int64?

    var progressFraction: Double {
        guard totalPages > 0 else { return 0 }
        return Double(completedPages) / Double(totalPages)
    }
    var isTerminal: Bool { status == "COMPLETED" || status == "FAILED" || status == "CANCELLED" }
}

// MARK: - Global search

struct HelperGlobalSearchResponse: Decodable {
    let query: String
    let groups: [HelperGlobalSearchGroup]
}

struct HelperGlobalSearchGroup: Decodable, Identifiable, Hashable {
    let sourceId: String
    let sourceName: String
    let entries: [HelperManga]
    let error: String?
    var id: String { sourceId }
}

// MARK: - Stats / suggestions / alternatives / backup / filters

struct HelperStats: Decodable {
    let totalChapters: Int
    let distinctManga: Int
    let favouritesCount: Int
    let longestStreakDays: Int
    let topSources: [HelperStatsSource]
}

struct HelperStatsSource: Decodable, Identifiable, Hashable {
    let sourceId: String
    let sourceName: String
    let count: Int
    var id: String { sourceId }
}

struct HelperSuggestions: Decodable {
    let entries: [HelperSuggestedManga]
}

struct HelperSuggestedManga: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let coverUrl: String
    let sourceId: String
    let publicUrl: String
    let description: String
}

struct HelperAlternatives: Decodable {
    let entries: [HelperAlternativeMatch]
}

struct HelperAlternativeMatch: Decodable, Hashable, Identifiable {
    let sourceId: String
    let sourceName: String
    let manga: HelperSuggestedManga
    var id: String { sourceId + "/" + manga.id }
}

struct HelperBackupImportResult: Decodable {
    let ok: Bool
    let importedFavourites: Int
    let importedHistory: Int
}

struct HelperSourceFilters: Decodable {
    let filters: [HelperSourceFilter]
}

struct HelperSourceFilter: Decodable, Identifiable, Hashable {
    let name: String
    let typeName: String
    let values: [String]
    var id: String { name }
}

// MARK: - Tracker (normalized — all services)

/// The helper returns the same shape for every tracker service
/// (AniList / MyAnimeList / Kitsu / Shikimori / Bangumi / MangaBaka), so the
/// Swift client parses one type regardless of which service was queried.
struct TrackerSearchResponse: Decodable { let results: [TrackerHit] }

struct TrackerHit: Decodable, Identifiable, Hashable {
    let id: Int
    let title: String
    let altTitle: String?
    let cover: String?
    let url: String
}
struct AniListTitle: Decodable, Hashable {
    let romaji: String?
    let english: String?
    let native: String?
}
struct AniListCover: Decodable, Hashable { let large: String? }

// MARK: - AniList browse feed (public GraphQL — trending / popular / top-rated)

struct AniListBrowseResponse: Decodable {
    let data: AniListBrowseData?
}

struct AniListBrowseData: Decodable {
    var trending: AniListBrowsePage? = nil
    var manhwa: AniListBrowsePage? = nil   // AniList countryOfOrigin: KR
    var manhua: AniListBrowsePage? = nil   // AniList countryOfOrigin: CN
    var manga: AniListBrowsePage? = nil    // AniList countryOfOrigin: JP
    var popular: AniListBrowsePage? = nil  // (MangaBaka fallback rail)
    var topRated: AniListBrowsePage? = nil
}

struct AniListBrowsePage: Decodable {
    let media: [AniListBrowseMedia]
}

struct AniListBrowseMedia: Decodable, Identifiable, Hashable {
    let id: Int
    let title: AniListTitle
    let coverImage: AniListCover?
    var bannerImage: String? = nil
    let isAdult: Bool?
    let genres: [String]?
    let averageScore: Int?

    var bestTitle: String { title.english ?? title.romaji ?? title.native ?? "Untitled" }
    var coverURL: String { coverImage?.large ?? "" }
    /// Wide backdrop for the hero (falls back to the cover when no banner).
    var backdropURL: String { bannerImage ?? coverImage?.large ?? "" }
    var topGenre: String? { genres?.first }
}

// MARK: - MangaBaka discovery feed (public REST — search-first, ranked client-side)
//
// AniList disabled its public API, so the discovery feed now comes from the
// MangaBaka series database (https://api.mangabaka.dev). The API is search-first
// (there is NO trending/sort endpoint), so we fetch broad/filtered searches and
// rank them client-side by global popularity or rating. Response shape:
//   { status, pagination, data:[ series ] }
// Each series is mapped onto the existing `AniListBrowseMedia` shape so the
// FeedView UI is unchanged.

struct MangaBakaSearchResponse: Decodable {
    let data: [MangaBakaSeries]?
}

struct MangaBakaImage: Decodable { let x1: String? }
struct MangaBakaRaw: Decodable { let url: String? }

struct MangaBakaCover: Decodable {
    let x350: MangaBakaImage?
    let x250: MangaBakaImage?
    let raw: MangaBakaRaw?
}

struct MangaBakaPopularityGlobal: Decodable { let current: Int? }
struct MangaBakaPopularity: Decodable { let global: MangaBakaPopularityGlobal? }

struct MangaBakaSeries: Decodable {
    let id: Int?
    let title: String?
    let romanizedTitle: String?
    let nativeTitle: String?
    let cover: MangaBakaCover?
    let genres: [String]?
    let rating: Double?
    let popularity: MangaBakaPopularity?
    let type: String?
    let state: String?

    enum CodingKeys: String, CodingKey {
        case id, title, cover, genres, rating, popularity, type, state
        case romanizedTitle = "romanized_title"
        case nativeTitle = "native_title"
    }

    /// Sortable global-popularity number pulled out of the nested shape.
    var popularityScore: Int { popularity?.global?.current ?? 0 }

    /// Best available cover: prefer CDN thumbnails, fall back to the raw image.
    var coverURL: String { cover?.x350?.x1 ?? cover?.x250?.x1 ?? cover?.raw?.url ?? "" }

    var displayTitle: String { title ?? romanizedTitle ?? nativeTitle ?? "Untitled" }

    /// Worth showing only with a cover and a real title — the DB is full of
    /// 1–2 char placeholder / merged entries we don't want on the grid.
    var isUsable: Bool {
        state != "merged"
            && !coverURL.isEmpty
            && (title ?? "").trimmingCharacters(in: .whitespaces).count >= 3
    }

    /// "school_life" -> "School Life"
    private static func prettyGenre(_ g: String) -> String {
        g.split(separator: "_")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// Map onto the AniList-media shape the FeedView already renders.
    func toBrowseMedia() -> AniListBrowseMedia {
        AniListBrowseMedia(
            id: id ?? abs(displayTitle.hashValue),
            title: AniListTitle(
                romaji: romanizedTitle ?? displayTitle,
                english: title ?? displayTitle,
                native: nativeTitle
            ),
            coverImage: AniListCover(large: coverURL),
            isAdult: false,
            genres: (genres ?? []).map { Self.prettyGenre($0) },
            averageScore: rating.map { Int($0.rounded()) }
        )
    }
}
