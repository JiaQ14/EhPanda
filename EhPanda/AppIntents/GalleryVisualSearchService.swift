//
//  GalleryVisualSearchService.swift
//  EhPanda
//

import CoreGraphics
import Foundation
import Vision

struct VisualGallerySearchOutput: Sendable {
    let query: String
    let entities: [GalleryEntity]
    let scope: VisualSearchScope
    var onlineFailed = false
    var indexing = false

    var results: VisualSearchResults {
        .init(ids: entities.map(\.id), query: query, scope: scope, onlineFailed: onlineFailed, indexing: indexing)
    }

    var navigationRoute: AppIntentRoute { .visual(results) }
}

struct GalleryRecognizedLine: Equatable, Sendable {
    let text: String
    let confidence: Float
    let isTitle: Bool
}

enum GallerySearchTextExtractor {
    private static let ignoredExactValues = Set([
        "back", "menu", "more", "read", "reading", "favorite", "favorites",
        "返回", "菜单", "更多", "阅读", "收藏", "评分", "页数", "下载", "搜索", "书库",
        "戻る", "読む", "お気に入り", "検索", "ダウンロード", "search", "download", "pages",
        "language", "rating", "chinese", "japanese", "english", "translated", "original"
    ])

    static func queries(from lines: [GalleryRecognizedLine], limit: Int = 3) -> [String] {
        var seen = Set<String>()
        return lines
            .filter { $0.confidence >= 0.4 && $0.confidence <= 1 }
            .compactMap { line -> (String, Int)? in
                let text = clean(line.text)
                guard text.count >= 2,
                      text.count <= 120,
                      !text.contains("://"), !text.lowercased().hasPrefix("www."),
                      !ignoredExactValues.contains(text.lowercased()),
                      text.unicodeScalars.contains(where: CharacterSet.letters.contains)
                else { return nil }
                let score = (line.isTitle ? 1_000 : 0) + Int(line.confidence * 100)
                    + min(text.count, 100)
                return (text, score)
            }
            .sorted { $0.1 > $1.1 }
            .compactMap { text, _ in
                seen.insert(text.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )).inserted ? text : nil
            }
            .prefix(limit)
            .map { $0 }
    }

    private static func clean(_ value: String) -> String {
        value
            .replacingOccurrences(
                of: #"(?i)^\s*(?:author|artist|title|作者|标题|標題|書名|作品名|タイトル|作家|작가|제목)\s*[:：]\s*"#,
                with: "", options: .regularExpression
            )
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \Character.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}

struct GalleryVisualSearchRanker {
    static let minimumScore = 0.56

    private let queries: [(text: String, pairs: Set<String>)]

    init(queries: [String]) {
        self.queries = queries.compactMap {
            let text = Self.normalized($0)
            return text.isEmpty ? nil : (text, Self.bigrams(text))
        }
    }

    func textScore(title: String) -> Double {
        guard !queries.isEmpty else { return 0 }
        let title = Self.normalized(title)
        guard !title.isEmpty else { return 0 }
        var pairs: Set<String>?
        var best = 0.0
        for query in queries {
            if title == query.text { return 1 }
            if title.contains(query.text) || query.text.contains(title) {
                let length = min(title.count, query.text.count)
                let ratio = Double(length) / Double(max(title.count, query.text.count))
                best = max(best, length >= 5 ? 0.55 + 0.45 * ratio : ratio)
            } else {
                // Share title pairs across OCR lines, but skip them for direct matches.
                let titlePairs = pairs ?? Self.bigrams(title)
                pairs = titlePairs
                let overlap = query.pairs.reduce(0) { $0 + (titlePairs.contains($1) ? 1 : 0) }
                best = max(best, 2 * Double(overlap) / Double(titlePairs.count + query.pairs.count))
            }
        }
        return best
    }

    static func combinedScore(text: Double, imageDistance: Double?) -> Double {
        guard let imageDistance, imageDistance.isFinite, imageDistance >= 0 else { return text }
        // Revision 2 uses normalized feature prints. Weak image evidence must not
        // make an unrelated history entry eligible, or penalize an exact title.
        let image = max(0, 1 - imageDistance / 1.1)
        let best = max(image, text)
        return best + (1 - best) * min(image, text) * 0.5
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    private static func bigrams(_ value: String) -> Set<String> {
        let characters = Array(value)
        guard characters.count > 1 else { return Set([value]) }
        return Set(zip(characters, characters.dropFirst()).map {
            String([$0.0, $0.1])
        })
    }
}

enum GalleryVisualSearchImageLoader {
    static func data(from url: URL, session: URLSession, timeout: TimeInterval = 8) async -> Data? {
        if url.isFileURL {
            return await Task.detached(priority: .utility) {
                try? Data(contentsOf: url, options: .mappedIfSafe)
            }
            .value
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        guard let (data, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode)
        else { return nil }
        return data
    }
}

struct VisualMatch {
    let gallery: Gallery
    let textScore: Double
    let siteRank: Int?
    var distance: Double?
    var verifiedCover: Double?
    var thumbnail: Data?

    var score: Double {
        if let verifiedCover { return 1 + verifiedCover }
        let similarity = GalleryVisualSearchRanker.combinedScore(text: textScore, imageDistance: distance)
        // An interior page can be a good site match even if it looks nothing like the cover.
        return siteRank == nil ? similarity : max(0.85, similarity)
    }

    static func ranked(_ candidates: [VisualMatch]) -> [VisualMatch] {
        // When a near-duplicate exists, do not fill out the remaining cards with
        // merely similar compositions. Exact titles and server image hits stand alone.
        let nearest = candidates.compactMap(\.distance).filter { $0.isFinite && $0 >= 0 }.min() ?? 0
        let cutoff = min(0.35, nearest + 0.04)
        return candidates.filter {
            if $0.verifiedCover != nil { return true }
            if $0.siteRank != nil || $0.textScore >= GalleryVisualSearchRanker.minimumScore { return true }
            guard let distance = $0.distance, distance >= 0, distance <= cutoff else { return false }
            return $0.score >= GalleryVisualSearchRanker.minimumScore
        }.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.siteRank != $1.siteRank { return ($0.siteRank ?? .max) < ($1.siteRank ?? .max) }
            return $0.gallery.id < $1.gallery.id
        }
    }
}

final class GalleryVisualSearchService: @unchecked Sendable {
    static let shared = GalleryVisualSearchService()

    private let galleryService: IntentGalleryService
    private let databaseClient: DatabaseClient
    private let session: URLSession
    private let index: VisualCoverIndex

    init(
        galleryService: IntentGalleryService = .shared,
        databaseClient: DatabaseClient = .live,
        session: URLSession = .shared,
        index: VisualCoverIndex = .shared
    ) {
        self.galleryService = galleryService
        self.databaseClient = databaseClient
        self.session = session
        self.index = index
    }

    func refreshIndex() async {
        let request = VisualCoverIndex.Request()
        guard AppIntentPreferences.enablesVisualSearch, request.session != nil, !Task.isCancelled else { return }
        let library = await galleryService.visualLibrary()
        guard !Task.isCancelled, BrowsingSession.canRecord(request.session) else { return }
        await index.refresh(VisualCoverIndex.covers(library), request: request)
    }

    func search(
        image: CGImage, labels: [String] = [], systemPreview: Bool = false,
        fileID: VisualSearchNetwork.FileID? = nil, scope: VisualSearchScope = AppIntentPreferences.visualSearchScope
    ) async -> VisualGallerySearchOutput? {
        // A cancelled or superseded request must not navigate to an empty results screen.
        guard scope.isCurrent else { return nil }
        let request = VisualCoverIndex.Request()
        let epoch = request.session
        async let target = try? GenerateImageFeaturePrintRequest(.revision2).perform(on: image)
        async let recognized = recognizeText(in: image)
        let library = await galleryService.visualLibrary()
        guard scope.isCurrent else { return nil }
        let covers = VisualCoverIndex.covers(library)
        if epoch != nil { await index.refresh(covers, request: request) }
        let feature = await target
        guard scope.isCurrent else { return nil }
        var distances = [String: Double]()
        if let feature { distances = await index.distances(to: feature, covers: covers) }
        guard scope.isCurrent else { return nil }
        var verification = CoverVerification(image: image)
        let scores = verification.matches(distances: distances, covers: covers)
        guard scope.isCurrent else { return nil }
        var confirmed = CoverVerification.confirmed(scores)
        var recentMatches = [Gallery]()
        if confirmed.isEmpty, BrowsingSession.canRecord(epoch), AppIntentPreferences.enablesVisualSearch {
            let recent = await databaseClient.recentVisualPages()
            guard BrowsingSession.canRecord(epoch), scope.isCurrent else { return nil }
            let matches = verification.cachedPages(pages: recent)
            guard scope.isCurrent else { return nil }
            if !matches.isEmpty {
                recentMatches = await databaseClient.galleries(withIDs: Array(matches.keys))
                for gallery in recentMatches { confirmed[gallery.id] = matches[gallery.id] }
            }
        }
        guard scope.isCurrent else { return nil }
        let localPreview = systemPreview && !confirmed.isEmpty
        let queries: [String]
        let remote: VisualRemoteMatches
        let history: [Gallery]
        if localPreview {
            // Verified previews use only the image score. Don't gate thumbnail
            // loading on OCR; "More results" still performs the full search.
            queries = []
            remote = .init()
            history = []
        } else {
            queries = GallerySearchTextExtractor.queries(from: await recognized)
            guard scope.isCurrent else { return nil }
            let filter = await MainActor.run { databaseClient.fetchFilterSynchronously(range: .search) }
            async let online = VisualSearchNetwork(session: session).search(
                image: image, queries: queries, filter: filter,
                scope: scope, epoch: epoch, fileID: fileID
            )
            history = queries.isEmpty ? [] : await MainActor.run {
                databaseClient.fetchHistoryGalleries(fetchLimit: 100)
            }
            remote = await online
        }
        guard scope.isCurrent else { return nil }

        var verified: [VisualMatch]
        if remote.exactFile {
            // Exact file hits are authoritative. OCR and similar covers must not dilute or reorder them.
            verified = remote.galleries.enumerated().map { position, gallery in
                VisualMatch(gallery: gallery, textScore: 0, siteRank: position)
            }
        } else {
            var galleries = remote.galleries
            galleries.appendUniqueGalleries(recentMatches)
            if localPreview {
                galleries.appendUniqueGalleries(library.filter { confirmed[$0.id] != nil }.map(\.gallery))
            } else {
                galleries.appendUniqueGalleries(library.map(\.gallery))
            }
            if !history.isEmpty { galleries.appendUniqueGalleries(history) }
            let alternateTitles = queries.isEmpty ? [:] : Dictionary(
                library.lazy.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first }
            )
            verified = Self.candidates(
                galleries: galleries, queries: queries, alternateTitles: alternateTitles,
                distances: distances, imageIDs: remote.imageIDs, verifiedCovers: confirmed
            )
            guard scope.isCurrent else { return nil }
            // Only plausible text hits need extra thumbnails for verification.
            if let feature, !queries.isEmpty {
                let pending = verified.indices.filter {
                    verified[$0].distance == nil && verified[$0].textScore >= 0.3 && verified[$0].siteRank == nil
                }.sorted { verified[$0].textScore > verified[$1].textScore }
                await populate(&verified, indices: Array(pending.prefix(6)), covers: covers, target: feature)
                guard scope.isCurrent else { return nil }
            }
        }
        var ranked = VisualMatch.ranked(verified)
        let needsThumbnail = ranked.indices.prefix(5).filter { ranked[$0].thumbnail == nil }
        await populate(&ranked, indices: needsThumbnail, covers: covers, target: nil)
        guard scope.isCurrent else { return nil }
        let ids = Set(ranked.map(\.gallery.id))
        let downloads = library.filter { ids.contains($0.id) }
        let downloadIDs = Set(downloads.map(\.id))
        let newMatches = remote.galleries.filter { ids.contains($0.id) && !downloadIDs.contains($0.id) }
        if !newMatches.isEmpty { await databaseClient.cacheGalleries(newMatches) }
        if !downloads.isEmpty {
            await MainActor.run {
                guard scope.isCurrent else { return }
                let existing = Set(databaseClient.galleries(withIDs: Array(downloadIDs)).map(\.id))
                for item in downloads where !existing.contains(item.id) { databaseClient.prepareDownload(item) }
            }
        }

        let entities = ranked.map { match in
            var entity = GalleryEntity(gallery: match.gallery)
            entity.visualThumbnail = match.thumbnail
            entity.isVisualResult = true
            return entity
        }
        let indexing = await index.isIndexing
        guard scope.isCurrent else { return nil }
        return .init(
            query: queries.first ?? labels.first ?? "", entities: entities, scope: scope,
            onlineFailed: remote.failed, indexing: indexing
        )
    }

    static func candidates(
        galleries: [Gallery], queries: [String], alternateTitles: [String: String],
        distances: [String: Double], imageIDs: Set<String>, verifiedCovers: [String: Double] = [:]
    ) -> [VisualMatch] {
        let ranker = GalleryVisualSearchRanker(queries: queries)
        return galleries.enumerated().compactMap { rank, gallery in
            let distance = distances[gallery.id]
            let siteRank = imageIDs.contains(gallery.id) ? rank : nil
            var text = 0.0
            if !queries.isEmpty {
                text = ranker.textScore(title: gallery.title)
                if text < 1 {
                    let trimmed = gallery.trimmedTitle
                    if trimmed != gallery.title { text = max(text, ranker.textScore(title: trimmed)) }
                    if text < 1, let alternate = alternateTitles[gallery.id],
                       alternate != gallery.title, alternate != trimmed {
                        text = max(text, ranker.textScore(title: alternate))
                    }
                }
            }
            let verified = verifiedCovers[gallery.id]
            guard verified != nil || distance != nil || siteRank != nil || text >= 0.3 else { return nil }
            return VisualMatch(
                gallery: gallery, textScore: text, siteRank: siteRank, distance: distance, verifiedCover: verified
            )
        }
    }

    private func populate(
        _ matches: inout [VisualMatch], indices: [Int], covers: [String: VisualCoverIndex.Snapshot],
        target: FeaturePrintObservation?
    ) async {
        await withTaskGroup(of: (Int, VisualMatch).self) { group in
            for position in indices {
                let match = matches[position]
                let local = covers[match.gallery.id]?.url
                group.addTask { [session] in
                    var updated = match
                    let cached = match.gallery.coverURL.flatMap(CoverVerification.cachedFile(for:))
                    for url in [local, cached, match.gallery.coverURL].compactMap({ $0 }) {
                        guard !Task.isCancelled else { break }
                        guard let data = await GalleryVisualSearchImageLoader.data(
                            from: url, session: session, timeout: 2
                        ),
                              let cover = VisualImage.thumbnail(data, maxSize: 512) else { continue }
                        updated.thumbnail = VisualImage.jpeg(cover, maxSize: 240)
                        if let target,
                           let feature = try? await GenerateImageFeaturePrintRequest(.revision2).perform(on: cover) {
                            updated.distance = try? target.distance(to: feature)
                        }
                        break
                    }
                    return (position, updated)
                }
            }
            for await (position, match) in group { matches[position] = match }
        }
    }

    private func recognizeText(in image: CGImage) async -> [GalleryRecognizedLine] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        let preferred = request.supportedRecognitionLanguages.filter {
            ["en", "ja", "zh", "ko"].contains($0.languageCode?.identifier ?? "")
        }
        request.recognitionLanguages += preferred.filter { !request.recognitionLanguages.contains($0) }
        guard let observations = try? await request.perform(on: image) else { return [] }
        return observations.map {
            GalleryRecognizedLine(text: $0.transcript, confidence: $0.confidence, isTitle: $0.isTitle)
        }
    }
}
