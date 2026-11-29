import Foundation

struct SyncPushResult: Sendable {
    let favs: Bool
    let history: Bool
}

struct NyoraSyncStatusResponse: Decodable, Sendable {
    let isConfigured: Bool
    let isAuthenticated: Bool
    let userId: String
    let email: String
    let lastSyncTimestamp: String
    let googleDesktopClientId: String
    let googleServerClientId: String

    private enum CodingKeys: String, CodingKey {
        case isConfigured
        case isAuthenticated
        case userId
        case email
        case lastSyncTimestamp
        case googleDesktopClientId
        case googleServerClientId
    }

    init(
        isConfigured: Bool = false,
        isAuthenticated: Bool = false,
        userId: String = "",
        email: String = "",
        lastSyncTimestamp: String = "",
        googleDesktopClientId: String = "",
        googleServerClientId: String = ""
    ) {
        self.isConfigured = isConfigured
        self.isAuthenticated = isAuthenticated
        self.userId = userId
        self.email = email
        self.lastSyncTimestamp = lastSyncTimestamp
        self.googleDesktopClientId = googleDesktopClientId
        self.googleServerClientId = googleServerClientId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isConfigured = try container.decodeIfPresent(Bool.self, forKey: .isConfigured) ?? false
        isAuthenticated = try container.decodeIfPresent(Bool.self, forKey: .isAuthenticated) ?? false
        userId = try container.decodeIfPresent(String.self, forKey: .userId) ?? ""
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
        lastSyncTimestamp = try container.decodeIfPresent(String.self, forKey: .lastSyncTimestamp) ?? ""
        googleDesktopClientId = try container.decodeIfPresent(String.self, forKey: .googleDesktopClientId) ?? ""
        googleServerClientId = try container.decodeIfPresent(String.self, forKey: .googleServerClientId) ?? ""
    }
}

struct NyoraSyncOkResponse: Decodable, Sendable {
    let ok: Bool
}

/// Builds reader image URLs without feeding the helper's own `/image` URL back
/// through the proxy. `/manga/pages` may return either a raw CDN URL (older
/// helpers) or an already-proxied loopback URL (current helpers), so this must
/// stay idempotent while both response shapes exist in users' caches.
enum ImageProxyURLBuilder {
    static func url(baseURL: URL, for page: HelperImagePage) -> URL? {
        if let pageURL = URL(string: page.url), isHelperImageProxy(pageURL, baseURL: baseURL) {
            return pageURL
        }

        var components = URLComponents(
            url: baseURL.appendingPathComponent("image"),
            resolvingAgainstBaseURL: false
        )
        var items = [URLQueryItem(name: "u", value: page.url)]
        for (key, value) in page.headers {
            items.append(URLQueryItem(name: "h", value: "\(key):\(value)"))
        }
        components?.queryItems = items
        return components?.url
    }

    static func isHelperImageProxy(_ pageURL: URL, baseURL: URL) -> Bool {
        guard let page = URLComponents(url: pageURL, resolvingAgainstBaseURL: false),
              let base = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else { return false }

        return page.scheme?.lowercased() == base.scheme?.lowercased()
            && page.host?.lowercased() == base.host?.lowercased()
            && page.port == base.port
            && page.path == "/image"
    }
}

actor NyoraHelperBridge {
    struct HelperState {
        var status: HelperStatus
        var baseUrl: String
        var error: String?
    }

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        return URLSession(configuration: cfg)
    }()

    private var baseUrl: URL?
    private var stateHandler: (@Sendable (HelperState) async -> Void)?
    private let launcher = HelperLauncher()

    // MARK: Lifecycle

    func start(onStateChange handler: @Sendable @escaping (HelperState) async -> Void) async {
        stateHandler = handler
        await emit(.init(status: .starting, baseUrl: ""))

        let result = await launcher.launchIfNeeded()
        switch result {
        case .alreadyRunning, .launched:
            if let url = await waitForHelper(timeoutSeconds: 20) {
                baseUrl = url
                await emit(.init(status: .running, baseUrl: url.absoluteString))
            } else {
                let extra = await launcher.collectStderr().map { ": \($0)" } ?? ""
                await emit(.init(status: .error, baseUrl: "",
                                 error: "Helper failed to bind a port within 20s\(extra)"))
            }
        case .javaMissing:
            await emit(.init(status: .error, baseUrl: "",
                             error: "Java 17+ not found. Install with `brew install openjdk@17` or set NYORA_JAVA."))
        case .jarMissing:
            await emit(.init(status: .error, baseUrl: "",
                             error: "nyora-helper.jar not found. Run `./gradlew :shared:helperJar`."))
        case let .failed(message):
            await emit(.init(status: .error, baseUrl: "", error: "Launch failed: \(message)"))
        }
    }

    func stop() async {
        baseUrl = nil
        await launcher.terminate()
        await emit(.init(status: .stopped, baseUrl: ""))
    }

    func currentBaseUrl() -> URL? { baseUrl }

    // MARK: Sources

    func fetchSources() async throws -> [SourceSummary] {
        let response: HelperSourcesResponse = try await get("/sources")
        return response.sources.map(SourceSummary.init)
    }

    func refreshSources() async throws -> [SourceSummary] {
        let response: HelperSourcesResponse = try await post("/sources/refresh")
        return response.sources.map(SourceSummary.init)
    }

    func replaceCatalogue(url: String) async throws -> [HelperSource] {
        let response: HelperSourcesResponse = try await post("/sources/catalogue", body: ["url": url])
        return response.sources
    }

    func install(sourceId: String) async throws -> SourceSummary {
        let response: HelperSourceResponse = try await post("/sources/install?id=\(sourceId.urlEscaped)")
        return SourceSummary(response.source)
    }

    func uninstall(sourceId: String) async throws -> SourceSummary {
        let response: HelperSourceResponse = try await post("/sources/uninstall?id=\(sourceId.urlEscaped)")
        return SourceSummary(response.source)
    }

    func togglePin(sourceId: String) async throws -> [SourceSummary] {
        let response: HelperSourcesResponse = try await post("/sources/pin?id=\(sourceId.urlEscaped)")
        return response.sources.map(SourceSummary.init)
    }

    /// Bulk-replace the engine's installed set with exactly `ids` (POST /sources/setInstalled).
    /// Mirrors the app's client-side curated set into the engine DB so NyoraSync source-prefs sync
    /// pushes the user's real installed set. One call, no per-source install storm.
    @discardableResult
    func setInstalledSources(ids: [String]) async throws -> [SourceSummary] {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        var req = URLRequest(url: base.appendingPathComponent("sources/setInstalled"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ids)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw HelperError(error: "setInstalled failed")
        }
        let decoded = try JSONDecoder().decode(HelperSourcesResponse.self, from: data)
        return decoded.sources.map(SourceSummary.init)
    }

    func catalog() async throws -> [HelperCatalogEntry] {
        let response: HelperCatalogResponse = try await get("/sources/catalog")
        return response.entries
    }

    // MARK: Library — history + favourites

    func history(limit: Int = 100) async throws -> [HelperHistoryRow] {
        let response: HelperHistoryResponse = try await get("/library/history?limit=\(limit)")
        return response.entries
    }

    func recordHistory(mangaId: String, sourceId: String, chapterId: String, chapterTitle: String, page: Int, percent: Float) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let q = "mangaId=\(mangaId.urlEscaped)&sourceId=\(sourceId.urlEscaped)&chapterId=\(chapterId.urlEscaped)&chapterTitle=\(chapterTitle.urlEscaped)&page=\(page)&percent=\(percent)"
        let _: OkResponse = try await post("/library/history/record?\(q)")
    }

    func removeHistory(mangaId: String) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/library/history/remove?mangaId=\(mangaId.urlEscaped)")
    }

    func clearHistory() async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/library/history/clear")
    }

    func clearDatabase() async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/library/clear")
    }

    func favourites() async throws -> [HelperManga] {
        let response: HelperFavouritesResponse = try await get("/library/favourites")
        return response.entries
    }

    func isFavourited(mangaId: String) async throws -> Bool {
        let response: HelperFavouritedResponse = try await get("/library/favourites/check?mangaId=\(mangaId.urlEscaped)")
        return response.favourited
    }

    func toggleFavourite(mangaId: String) async throws -> Bool {
        let response: HelperFavouritedResponse = try await post("/library/favourites/toggle?mangaId=\(mangaId.urlEscaped)")
        return response.favourited
    }

    // MARK: Library — bookmarks

    func bookmarks() async throws -> [HelperBookmark] {
        let response: HelperBookmarksResponse = try await get("/library/bookmarks")
        return response.entries
    }

    func addBookmark(mangaId: String, chapterId: String, chapterTitle: String, page: Int, note: String = "") async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let q = "mangaId=\(mangaId.urlEscaped)&chapterId=\(chapterId.urlEscaped)&chapterTitle=\(chapterTitle.urlEscaped)&page=\(page)&note=\(note.urlEscaped)"
        let _: OkResponse = try await post("/library/bookmarks/add?\(q)")
    }

    func removeBookmark(id: Int64) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/library/bookmarks/remove?id=\(id)")
    }

    func removeBookmarkForPage(mangaId: String, chapterId: String, page: Int) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let q = "mangaId=\(mangaId.urlEscaped)&chapterId=\(chapterId.urlEscaped)&page=\(page)"
        let _: OkResponse = try await post("/library/bookmarks/remove?\(q)")
    }

    func isPageBookmarked(mangaId: String, chapterId: String, page: Int) async throws -> Bool {
        let q = "mangaId=\(mangaId.urlEscaped)&chapterId=\(chapterId.urlEscaped)&page=\(page)"
        let response: HelperBookmarkedResponse = try await get("/library/bookmarks/check?\(q)")
        return response.bookmarked
    }

    // MARK: Library — updates

    func updates() async throws -> [HelperUpdate] {
        let response: HelperUpdatesResponse = try await get("/library/updates")
        return response.entries
    }

    func refreshUpdates() async throws -> HelperUpdatesRefreshResult {
        return try await post("/library/updates/refresh")
    }

    func markUpdatesSeen(mangaId: String? = nil) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        if let mangaId {
            let _: OkResponse = try await post("/library/updates/seen?mangaId=\(mangaId.urlEscaped)")
        } else {
            let _: OkResponse = try await post("/library/updates/seen")
        }
    }

    // MARK: Local CBZ reader

    func scanLocalFolder(_ folder: String) async throws -> [HelperLocalCbz] {
        let response: HelperLocalScanResponse = try await get("/local/scan?folder=\(folder.urlEscaped)")
        return response.entries
    }

    func openLocalChapter(_ cbzPath: String) async throws -> HelperLocalChapter {
        return try await get("/local/chapter?cbz=\(cbzPath.urlEscaped)")
    }

    // MARK: Browse

    func popular(sourceId: String, page: Int) async throws -> [MangaSummary] {
        let response: HelperBrowseResponse = try await get(
            "/sources/popular?id=\(sourceId.urlEscaped)&page=\(page)"
        )
        return response.entries.map { MangaSummary($0, sourceName: sourceId) }
    }

    func latest(sourceId: String, page: Int) async throws -> [MangaSummary] {
        let response: HelperBrowseResponse = try await get(
            "/sources/latest?id=\(sourceId.urlEscaped)&page=\(page)"
        )
        return response.entries.map { MangaSummary($0, sourceName: sourceId) }
    }

    func search(sourceId: String, query: String, page: Int) async throws -> [MangaSummary] {
        let response: HelperBrowseResponse = try await get(
            "/sources/search?id=\(sourceId.urlEscaped)&q=\(query.urlEscaped)&page=\(page)"
        )
        return response.entries.map { MangaSummary($0, sourceName: sourceId) }
    }

    /// Per-source search that returns the raw `HelperManga` entries (not the
    /// lossy `MangaSummary` projection). Used by the client-side incremental
    /// global-search fan-out so each source's results can be published into a
    /// `HelperGlobalSearchGroup` as soon as that source finishes, instead of
    /// blocking on the all-or-nothing server `/search/global` endpoint.
    /// Hits the same `/sources/search` endpoint `search(...)` uses.
    func searchGroup(sourceId: String, query: String, page: Int) async throws -> [HelperManga] {
        let response: HelperBrowseResponse = try await get(
            "/sources/search?id=\(sourceId.urlEscaped)&q=\(query.urlEscaped)&page=\(page)"
        )
        return response.entries
    }

    // MARK: Details + pages

    func details(sourceId: String, mangaUrl: String) async throws -> HelperDetailsResponse {
        return try await get(
            "/manga/details?id=\(sourceId.urlEscaped)&url=\(mangaUrl.urlEscaped)"
        )
    }

    func pages(sourceId: String, chapterUrl: String) async throws -> [HelperImagePage] {
        let response: HelperPagesResponse = try await get(
            "/manga/pages?id=\(sourceId.urlEscaped)&url=\(chapterUrl.urlEscaped)"
        )
        return response.pages
    }

    // MARK: Image proxy

    func imageProxyURL(for page: HelperImagePage) -> URL? {
        guard let base = baseUrl else { return nil }
        return ImageProxyURLBuilder.url(baseURL: base, for: page)
    }

    /// Loads page bytes from the helper image proxy. If the helper reports a
    /// Cloudflare challenge, solve it in the Mac WebView, register the cookie
    /// with the helper, then retry the same image exactly once.
    func imageData(from url: URL) async throws -> Data {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        let loader = HelperImageDataLoader(
            helperBaseURL: base,
            // Keep the shared session here: reader prefetch deliberately warms
            // URLCache.shared for these exact proxy URLs.
            fetch: { url in
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse else {
                    throw HelperError(error: "Non-HTTP image response")
                }
                return HelperImageHTTPResponse(data: data, statusCode: http.statusCode)
            },
            solve: { host in
                MacCloudflareSolver.diag("image: CF challenge detected host=\(host) → calling solve()")
                return await MacCloudflareSolver.shared.solve(host: host)
            },
            postClearance: { [self] host, cookieHeader in
                MacCloudflareSolver.diag("image: posting clearance host=\(host) before one retry")
                await postCloudflareClearance(host: host, cookieHeader: cookieHeader)
            }
        )
        return try await loader.data(from: url)
    }

    // MARK: Per-manga prefs

    func mangaPrefs(mangaId: String) async throws -> HelperMangaPrefs {
        return try await get("/manga/prefs?mangaId=\(mangaId.urlEscaped)")
    }

    func saveMangaPrefs(
        mangaId: String,
        readerMode: String,
        brightness: Double,
        contrast: Double,
        saturation: Double,
        hue: Double,
        palette: String
    ) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let q = "mangaId=\(mangaId.urlEscaped)&readerMode=\(readerMode.urlEscaped)"
            + "&brightness=\(brightness)&contrast=\(contrast)&saturation=\(saturation)"
            + "&hue=\(hue)&palette=\(palette.urlEscaped)"
        let _: OkResponse = try await post("/manga/prefs/save?\(q)")
    }

    func clearMangaPrefs(mangaId: String) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/manga/prefs/clear?mangaId=\(mangaId.urlEscaped)")
    }

    // MARK: Categories

    func categories() async throws -> [HelperCategory] {
        let response: HelperCategoriesResponse = try await get("/library/categories")
        return response.categories
    }

    func createCategory(title: String) async throws -> HelperCategory {
        struct CreateResponse: Decodable { let category: HelperCategory }
        let response: CreateResponse = try await post("/library/categories/create?title=\(title.urlEscaped)")
        return response.category
    }

    func renameCategory(id: Int64, title: String) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/library/categories/rename?id=\(id)&title=\(title.urlEscaped)")
    }

    func deleteCategory(id: Int64) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/library/categories/delete?id=\(id)")
    }

    func addToCategory(mangaId: String, categoryId: Int64) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post(
            "/library/categories/add?mangaId=\(mangaId.urlEscaped)&categoryId=\(categoryId)"
        )
    }

    func removeFromCategory(mangaId: String, categoryId: Int64) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post(
            "/library/categories/remove?mangaId=\(mangaId.urlEscaped)&categoryId=\(categoryId)"
        )
    }

    func categoriesForManga(mangaId: String) async throws -> [HelperCategory] {
        let response: HelperCategoriesResponse = try await get(
            "/library/categories/manga?mangaId=\(mangaId.urlEscaped)"
        )
        return response.categories
    }

    func favouritesIn(categoryId: Int64) async throws -> [HelperManga] {
        let response: HelperFavouritesResponse = try await get(
            "/library/favourites?categoryId=\(categoryId)"
        )
        return response.entries
    }

    // MARK: Downloads

    func downloads() async throws -> [HelperDownload] {
        let response: HelperDownloadsResponse = try await get("/downloads")
        return response.entries
    }

    func startDownload(sourceId: String, mangaUrl: String, chapterUrl: String, mangaTitle: String, chapterTitle: String) async throws -> HelperDownload {
        let q = "sourceId=\(sourceId.urlEscaped)&mangaUrl=\(mangaUrl.urlEscaped)&chapterUrl=\(chapterUrl.urlEscaped)"
            + "&mangaTitle=\(mangaTitle.urlEscaped)&chapterTitle=\(chapterTitle.urlEscaped)"
        let response: HelperDownloadResponse = try await post("/downloads/start?\(q)")
        return response.entry
    }

    /// Batch-enqueue a set of chapters (range / multi-select). `chapters` = [(url, title)].
    @discardableResult
    func enqueueDownloads(sourceId: String, mangaUrl: String, mangaTitle: String,
                          chapters: [(url: String, title: String)]) async throws -> [HelperDownload] {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        guard !chapters.isEmpty else { return [] }
        let q = "sourceId=\(sourceId.urlEscaped)&mangaUrl=\(mangaUrl.urlEscaped)&mangaTitle=\(mangaTitle.urlEscaped)"
        guard var comps = URLComponents(url: base.appendingPathComponent("downloads/enqueue"), resolvingAgainstBaseURL: false) else {
            throw HelperError(error: "Bad helper URL")
        }
        comps.percentEncodedQuery = q
        guard let url = comps.url else { throw HelperError(error: "Bad helper URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: chapters.map { ["url": $0.url, "title": $0.title] })
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            if let e = try? JSONDecoder().decode(HelperError.self, from: data) { throw e }
            throw HelperError(error: "Enqueue failed")
        }
        return (try? JSONDecoder().decode(HelperDownloadsResponse.self, from: data))?.entries ?? []
    }

    func cancelDownload(id: String) async throws {
        struct OkResponse: Decodable { let ok: Bool }
        let _: OkResponse = try await post("/downloads/cancel?id=\(id.urlEscaped)")
    }

    /// Re-queue a failed/cancelled download using the job's stored chapter info.
    @discardableResult
    func retryDownload(_ d: HelperDownload) async throws -> HelperDownload {
        try await startDownload(sourceId: d.sourceId, mangaUrl: "", chapterUrl: d.chapterUrl,
                                mangaTitle: d.mangaTitle, chapterTitle: d.chapterTitle)
    }

    func downloadSettings() async throws -> HelperDownloadSettings {
        let r: HelperDownloadSettingsResponse = try await get("/downloads/settings")
        return r.settings
    }

    @discardableResult
    func setDownloadSettings(maxConcurrent: Int, format: String) async throws -> HelperDownloadSettings {
        let r: HelperDownloadSettingsResponse = try await post(
            "/downloads/settings?maxConcurrent=\(maxConcurrent)&format=\(format.urlEscaped)")
        return r.settings
    }

    // MARK: Global search

    func globalSearch(query: String) async throws -> HelperGlobalSearchResponse {
        // Global search fans out across the whole curated catalogue server-side,
        // so give the request a long timeout — it must not be aborted mid-search.
        return try await get("/search/global?q=\(query.urlEscaped)", timeout: 600)
    }

    // MARK: Stats / suggestions / alternatives

    func stats() async throws -> HelperStats {
        return try await get("/stats")
    }

    func suggestions() async throws -> [HelperSuggestedManga] {
        let response: HelperSuggestions = try await get("/suggestions")
        return response.entries
    }

    func alternatives(title: String) async throws -> [HelperAlternativeMatch] {
        let response: HelperAlternatives = try await get(
            "/manga/alternatives?title=\(title.urlEscaped)"
        )
        return response.entries
    }

    // MARK: Backup

    func backupExport() async throws -> Data {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        let url = base.appendingPathComponent("backup/export")
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw HelperError(error: "Export failed")
        }
        return data
    }

    func backupImport(_ data: Data) async throws -> HelperBackupImportResult {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        let url = base.appendingPathComponent("backup/import")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let (respData, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            if let err = try? JSONDecoder().decode(HelperError.self, from: respData) { throw err }
            throw HelperError(error: "Import failed")
        }
        return try JSONDecoder().decode(HelperBackupImportResult.self, from: respData)
    }

    // MARK: Filters

    func sourceFilters(sourceId: String) async throws -> [HelperSourceFilter] {
        let response: HelperSourceFilters = try await get(
            "/sources/filters?id=\(sourceId.urlEscaped)"
        )
        return response.filters
    }

    func searchWithFilters(
        sourceId: String,
        query: String,
        page: Int,
        filters: [[String: Any]]
    ) async throws -> [MangaSummary] {
        var q = "/sources/search?id=\(sourceId.urlEscaped)&page=\(page)&q=\(query.urlEscaped)"
        if !filters.isEmpty {
            let data = try JSONSerialization.data(withJSONObject: filters, options: [])
            let json = String(decoding: data, as: UTF8.self)
            q += "&f=\(json.urlEscaped)"
        }
        let response: HelperBrowseResponse = try await get(q)
        return response.entries.map { MangaSummary($0, sourceName: sourceId) }
    }

    // MARK: NyoraSync

    func nyoraSyncStatus() async throws -> NyoraSyncStatusResponse {
        try await get("/nyorasync/status")
    }

    func nyoraSyncSignIn(email: String, password: String) async throws -> Bool {
        let response: NyoraSyncOkResponse = try await post("/nyorasync/signin?email=\(email.urlEscaped)&password=\(password.urlEscaped)")
        return response.ok
    }

    func nyoraSyncRegister(email: String, password: String) async throws -> Bool {
        let response: NyoraSyncOkResponse = try await post("/nyorasync/register?email=\(email.urlEscaped)&password=\(password.urlEscaped)")
        return response.ok
    }

    func nyoraSyncSignOut() async throws {
        let _: NyoraSyncOkResponse = try await post("/nyorasync/signout")
    }

    func nyoraSync() async throws {
        let _: NyoraSyncOkResponse = try await post("/nyorasync/sync")
    }

    func nyoraSyncRestoreFromCloud() async throws {
        let _: NyoraSyncOkResponse = try await post("/nyorasync/restore-from-cloud")
    }

    func nyoraSyncHasLocalData() async throws -> Bool {
        struct Response: Decodable { let hasLocalData: Bool }
        let resp: Response = try await get("/nyorasync/has-local-data")
        return resp.hasLocalData
    }

    // MARK: MangaBaka browse feed (public REST — no auth needed)

    /// Fetches Trending / Popular-manhwa / Top-rated manga from the MangaBaka
    /// series database. AniList disabled its public API, so discovery now comes
    /// from MangaBaka, which is search-first (no trending endpoint): we fetch a
    /// few broad/filtered searches in parallel and rank them client-side. Every
    /// call passes `content_rating=safe`, so NSFW titles never reach the feed
    /// regardless of `hideAdult`.
    /// Discover feed — AniList is PRIMARY (matches nyora-web), MangaBaka is the
    /// fallback used only when AniList is unreachable / rate-limited / empty.
    func anilistBrowse(hideAdult: Bool) async throws -> AniListBrowseData {
        if let feed = try? await anilistFeedNative(hideAdult: hideAdult) {
            return feed
        }
        return try await mangaBakaBrowse(hideAdult: hideAdult)
    }

    /// AniList public GraphQL discover feed (no auth). Aliased Page queries per
    /// rail — same shape as nyora-web's discover.js.
    private func anilistFeedNative(hideAdult: Bool) async throws -> AniListBrowseData {
        let fields = "id title { romaji english native } coverImage { large } bannerImage genres averageScore countryOfOrigin isAdult"
        func page(_ alias: String, _ filter: String, _ sort: String) -> String {
            "\(alias): Page(perPage: 30) { media(type: MANGA, isAdult: false, \(filter)sort: \(sort)) { \(fields) } }"
        }
        let query = """
        query {
          \(page("trending", "", "TRENDING_DESC"))
          \(page("manhwa", "countryOfOrigin: KR, ", "POPULARITY_DESC"))
          \(page("manhua", "countryOfOrigin: CN, ", "POPULARITY_DESC"))
          \(page("manga", "countryOfOrigin: JP, ", "POPULARITY_DESC"))
          \(page("topRated", "", "SCORE_DESC"))
        }
        """
        var req = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": query])
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw HelperError(error: "AniList HTTP error")
        }
        let feed = try JSONDecoder().decode(AniListBrowseResponse.self, from: data).data
        guard let feed, feed.trending?.media.isEmpty == false else {
            throw HelperError(error: "AniList returned nothing")
        }
        return feed
    }

    /// MangaBaka fallback feed (search-first, ranked client-side).
    private func mangaBakaBrowse(hideAdult: Bool) async throws -> AniListBrowseData {
        async let mangaPopular = mangaBakaRail(type: "manga", sortByRating: false)
        async let manhwaPopular = mangaBakaRail(type: "manhwa", sortByRating: false)
        async let mangaTopRated = mangaBakaRail(type: "manga", sortByRating: true)
        let trending = (try? await mangaPopular) ?? []
        let popular = (try? await manhwaPopular) ?? []
        let topRated = (try? await mangaTopRated) ?? []
        if trending.isEmpty && popular.isEmpty && topRated.isEmpty {
            throw HelperError(error: "Feed unavailable")
        }
        return AniListBrowseData(
            trending: AniListBrowsePage(media: trending),
            popular: AniListBrowsePage(media: popular),
            topRated: AniListBrowsePage(media: topRated)
        )
    }

    /// One MangaBaka search → a quality-filtered, client-side-ranked rail.
    private func mangaBakaRail(type: String, sortByRating: Bool) async throws -> [AniListBrowseMedia] {
        guard var comps = URLComponents(string: "https://api.mangabaka.dev/v1/series/search") else {
            throw HelperError(error: "Bad MangaBaka URL")
        }
        // `q` is required — a broad token matches the bulk of the catalogue.
        comps.queryItems = [
            URLQueryItem(name: "q", value: "a"),
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "content_rating", value: "safe"),
            URLQueryItem(name: "limit", value: "30"),
        ]
        guard let url = comps.url else { throw HelperError(error: "Bad MangaBaka URL") }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw HelperError(error: "MangaBaka feed unavailable")
        }
        let decoded = try JSONDecoder().decode(MangaBakaSearchResponse.self, from: data)
        let usable = (decoded.data ?? []).filter { $0.isUsable }
        let sorted = usable.sorted { lhs, rhs in
            sortByRating
                ? (lhs.rating ?? 0) > (rhs.rating ?? 0)
                : lhs.popularityScore > rhs.popularityScore
        }
        return sorted.prefix(24).map { $0.toBrowseMedia() }
    }

    // MARK: Tracker (generic — all services)

    /// Search a tracker service (`slug` = the service's `endpointSlug`). The
    /// helper normalizes every service's response to `[TrackerHit]`.
    func trackerSearch(slug: String, title: String, token: String) async throws -> [TrackerHit] {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        var comps = URLComponents(url: base.appendingPathComponent("tracker/\(slug)/search"),
                                  resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "title", value: title)]
        var req = URLRequest(url: comps?.url ?? base)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw HelperError(error: "\(slug) search failed")
        }
        return try JSONDecoder().decode(TrackerSearchResponse.self, from: data).results
    }

    /// Create-or-update the user's progress on a tracker service. The helper
    /// resolves any per-service user-id / rate-id internally.
    @discardableResult
    func trackerScrobble(
        slug: String,
        mediaId: Int,
        progress: Int,
        status: String = "reading",
        token: String
    ) async throws -> Bool {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        var comps = URLComponents(url: base.appendingPathComponent("tracker/\(slug)/scrobble"),
                                  resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "mediaId", value: String(mediaId)),
            URLQueryItem(name: "progress", value: String(progress)),
            URLQueryItem(name: "status", value: status),
        ]
        guard let url = comps?.url else { throw HelperError(error: "Bad URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { return false }
        return http.statusCode < 400
    }

    /// Password-grant sign-in (Kitsu) routed through the local helper. Kitsu's OAuth
    /// token endpoint is Cloudflare-challenged even from a residential IP, which a
    /// direct client-side POST can't clear — going through the helper lets its
    /// CloudflareInterceptor solve it (native WebView) and replay the request.
    func trackerPasswordLogin(slug: String, username: String, password: String)
        async throws -> (accessToken: String, refreshToken: String?) {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        var req = URLRequest(url: base.appendingPathComponent("tracker/\(slug)/login"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw HelperError(error: "Sign-in failed — check your email and password.")
        }
        struct LoginResponse: Decodable { let access_token: String?; let refresh_token: String? }
        guard let decoded = try? JSONDecoder().decode(LoginResponse.self, from: data),
              let token = decoded.access_token, !token.isEmpty else {
            throw HelperError(error: "Sign-in failed — check your email and password.")
        }
        return (token, decoded.refresh_token)
    }

    // MARK: Internals

    private func get<T: Decodable>(_ path: String, timeout: TimeInterval? = nil) async throws -> T {
        return try await call(path: path, method: "GET", timeout: timeout)
    }

    private func post<T: Decodable>(_ path: String) async throws -> T {
        return try await call(path: path, method: "POST")
    }

    private func post<T: Decodable>(_ path: String, body: [String: String]) async throws -> T {
        let data = try JSONEncoder().encode(body)
        return try await call(path: path, method: "POST", body: data)
    }

    /// A privacy-safe operation label for diagnostics. Helper request queries can contain
    /// search terms, manga/chapter URLs, account fields, and local paths, so diagnostics keep
    /// only the HTTP method and the first two static route components.
    nonisolated static func requestDiagnosticLabel(method: String, path: String) -> String {
        let routeComponents = path
            .split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .split(separator: "/", omittingEmptySubsequences: true)
            .prefix(2)
        let route = routeComponents.isEmpty ? "/" : "/" + routeComponents.joined(separator: "/")
        return "\(method.uppercased()) \(route)"
    }

    /// Builds a helper URL without allowing an embedded query to become part of the
    /// percent-encoded route. Callers pass routes and already-escaped queries together
    /// (for example `/sources/install?id=data%3Afoo`), so split them before appending.
    nonisolated static func requestURL(baseURL: URL, path: String) -> URL? {
        let routeAndQuery = path.split(
            separator: "?",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        let route = routeAndQuery[0].drop(while: { $0 == "/" })
        let routeURL = baseURL.appendingPathComponent(String(route))
        guard routeAndQuery.count == 2 else { return routeURL }

        var components = URLComponents(url: routeURL, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = String(routeAndQuery[1])
        return components?.url
    }

    private func call<T: Decodable>(path: String, method: String, timeout: TimeInterval? = nil,
                                    body: Data? = nil, triedCloudflare: Bool = false) async throws -> T {
        guard let base = baseUrl else { throw HelperError(error: "Helper not connected") }
        let requestLabel = Self.requestDiagnosticLabel(method: method, path: path)
        guard let url = Self.requestURL(baseURL: base, path: path) else {
            throw HelperError(error: "Invalid helper URL for \(requestLabel)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HelperError(error: "Non-HTTP response")
        }
        if http.statusCode >= 400 {
            if let helperErr = try? JSONDecoder().decode(HelperError.self, from: data) {
                // Cloudflare JS challenge → solve in a WebView, push the clearance to
                // the helper's cookie jar, and retry the request once.
                if let host = helperErr.cloudflareHost, !triedCloudflare {
                    MacCloudflareSolver.diag("bridge: CF challenge detected host=\(host) request=\(requestLabel) → calling solve()")
                    if let cookieHeader = await MacCloudflareSolver.shared.solve(host: host) {
                        MacCloudflareSolver.diag("bridge: solve() returned clearance, posting + retrying \(requestLabel)")
                        await postCloudflareClearance(host: host, cookieHeader: cookieHeader)
                        return try await call(path: path, method: method, timeout: timeout, body: body, triedCloudflare: true)
                    }
                    MacCloudflareSolver.diag("bridge: solve() returned NIL for host=\(host) → surfacing error")
                } else if triedCloudflare, helperErr.cloudflareHost != nil {
                    MacCloudflareSolver.diag("bridge: still challenged AFTER solve+retry request=\(requestLabel) → clearance rejected")
                }
                throw helperErr
            }
            throw HelperError(error: "HTTP \(http.statusCode)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            if let helperErr = try? JSONDecoder().decode(HelperError.self, from: data) {
                throw helperErr
            }
            print("[NyoraHelperBridge] Decode failed for \(requestLabel): \(error.localizedDescription)")
            throw HelperError(error: "Content unavailable for \(requestLabel). Please try again later.")
        }
    }

    /// The live domain (host) of a source — parser sources carry an empty baseUrl, so the
    /// app asks the engine (which opens the parser and reads `parser.domain`).
    func sourceDomain(id: String) async -> String? {
        struct DomainResponse: Decodable { let domain: String }
        let resp: DomainResponse? = try? await get("/sources/domain?id=\(id.urlEscaped)")
        let domain = resp?.domain ?? ""
        return domain.isEmpty ? nil : domain
    }

    /// Manually open the Cloudflare verification window for `host`, then register the solved
    /// clearance with the engine (enables the WebView relay for the host). Returns true if a
    /// clearance was obtained. Used by the "Solve Cloudflare" toolbar/toast actions.
    func solveCloudflareManually(host: String) async -> Bool {
        guard !host.isEmpty,
              let cookieHeader = await MacCloudflareSolver.shared.solve(host: host) else { return false }
        await postCloudflareClearance(host: host, cookieHeader: cookieHeader)
        return true
    }

    /// POST a solved `cf_clearance` cookie header to the helper for `host`.
    private func postCloudflareClearance(host: String, cookieHeader: String) async {
        guard let base = baseUrl else { return }
        var comps = URLComponents(url: base.appendingPathComponent("cloudflare/clearance"),
                                  resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "domain", value: host)]
        guard let url = comps?.url else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = cookieHeader.data(using: .utf8)
        _ = try? await session.data(for: req)
    }

    /// Polls helper.port + /health for up to `timeoutSeconds`, returning
    /// the base URL as soon as the helper responds.
    private func waitForHelper(timeoutSeconds: Int) async -> URL? {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let portFile = appSupport.appendingPathComponent("Nyora/helper.port")
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while Date() < deadline {
            if let portString = try? String(contentsOf: portFile, encoding: .utf8),
               let port = Int(portString.trimmingCharacters(in: .whitespacesAndNewlines)) {
                guard let candidate = URL(string: "http://127.0.0.1:\(port)") else { continue }
                do {
                    var req = URLRequest(url: candidate.appendingPathComponent("health"))
                    req.timeoutInterval = 0.8
                    let (_, response) = try await session.data(for: req)
                    if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                        return candidate
                    }
                } catch {
                    // Not ready yet, keep polling.
                }
            }
            try? await Task.sleep(nanoseconds: 300_000_000) // 0.3s
        }
        return nil
    }

    private func emit(_ state: HelperState) async {
        await stateHandler?(state)
    }
}

extension String {
    var urlEscaped: String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return addingPercentEncoding(withAllowedCharacters: unreserved) ?? self
    }
}

// MARK: - Adapters from HelperDTOs to UI summaries

extension SourceSummary {
    init(_ source: HelperSource) {
        self.init(
            id: source.id,
            name: source.name,
            lang: source.lang,
            engine: source.engine,
            isInstalled: source.isInstalled,
            isPinned: source.isPinned,
            isNsfw: source.isNsfw,
            iconUrl: source.iconUrl
        )
    }
}

extension MangaSummary {
    init(_ manga: HelperManga, sourceName: String) {
        self.init(
            id: manga.id,
            title: manga.title,
            sourceName: sourceName,
            coverUrl: manga.coverUrl,
            unread: manga.unread,
            progress: manga.progress,
            tags: manga.tags.map(\.title),
            url: manga.url
        )
    }

    init(_ row: HelperHistoryRow) {
        self.init(
            id: row.mangaId,
            title: row.mangaTitle,
            sourceName: row.sourceName,
            coverUrl: row.mangaCoverUrl,
            unread: 0,
            progress: row.percent,
            tags: []
        )
    }
}
