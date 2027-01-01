//
//  CacheClient.swift
//  EhPanda
//

import Foundation
import ImageIO
import BackgroundTasks
import Kanna
import Network
import ComposableArchitecture

struct CacheClient {
    var items: () async -> [GalleryCacheItem]
    var updates: () async -> AsyncStream<[GalleryCacheItem]>
    var itemUpdates: (String) async -> AsyncStream<GalleryCacheItem?>
    var refresh: () async -> Bool
    let item: (String) async -> GalleryCacheItem?
    let enqueue: (Gallery, GalleryDetail, CacheDownloadOptions) async -> Void
    let pause: (String) async -> Void
    let pauseAll: () async -> Void
    let resume: (String, CacheDownloadOptions) async -> Void
    let retryPage: (String, Int, CacheDownloadOptions) async -> Void
    let resumeAll: (CacheDownloadOptions) async -> Void
    var restoreInterrupted: (CacheDownloadOptions) async -> Void
    let delete: (String) async -> Void
    let deleteAll: () async -> Void
    let invalidatePage: (String, Int, UUID, UUID) async -> Void
    let localImageSnapshot: (String) async -> GalleryCacheImageSnapshot
}

extension CacheClient {
    static let live: Self = .init(
        items: { await GalleryCacheManager.shared.allItems() },
        updates: { await GalleryCacheManager.shared.updates() },
        itemUpdates: { await GalleryCacheManager.shared.itemUpdates(gid: $0) },
        refresh: { await GalleryCacheManager.shared.refresh(manual: true) },
        item: { await GalleryCacheManager.shared.item(gid: $0) },
        enqueue: {
            let operation = await GalleryCacheManager.shared.enqueue(
                gallery: $0,
                detail: $1,
                options: $2
            )
            await startUserInitiatedCacheOperation(operation)
        },
        pause: {
            let operationID = await GalleryCacheManager.shared.pause(gid: $0)
            if let operationID {
                await GalleryCacheBackgroundTaskCoordinator.shared.cancel(
                    operationID: operationID
                )
            }
        },
        pauseAll: {
            let operationIDs = await GalleryCacheManager.shared.pauseAll()
            await GalleryCacheBackgroundTaskCoordinator.shared.cancel(
                operationIDs: operationIDs
            )
        },
        resume: {
            let operation = await GalleryCacheManager.shared.resume(gid: $0, options: $1)
            await startUserInitiatedCacheOperation(operation)
        },
        retryPage: {
            let operation = await GalleryCacheManager.shared.resume(gid: $0, options: $2, page: $1)
            await startUserInitiatedCacheOperation(operation)
        },
        resumeAll: {
            let operations = await GalleryCacheManager.shared.resumeAll(options: $0)
            await startUserInitiatedCacheOperations(operations)
        },
        restoreInterrupted: { await GalleryCacheManager.shared.restoreInterrupted(options: $0) },
        delete: {
            let operationID = await GalleryCacheManager.shared.delete(gid: $0)
            if let operationID {
                await GalleryCacheBackgroundTaskCoordinator.shared.cancel(
                    operationID: operationID
                )
            }
        },
        deleteAll: {
            let operationIDs = await GalleryCacheManager.shared.deleteAll()
            await GalleryCacheBackgroundTaskCoordinator.shared.cancel(
                operationIDs: operationIDs
            )
        },
        invalidatePage: {
            await GalleryCacheManager.shared.invalidatePage(
                gid: $0,
                index: $1,
                directoryIdentifier: $2,
                pageIdentifier: $3
            )
        },
        localImageSnapshot: {
            await GalleryCacheManager.shared.localImageSnapshot(gid: $0)
        }
    )

    static let noop: Self = .init(
        items: { [] },
        updates: { AsyncStream { $0.finish() } },
        itemUpdates: { _ in AsyncStream { $0.finish() } },
        refresh: { true },
        item: { _ in nil },
        enqueue: { _, _, _ in },
        pause: { _ in },
        pauseAll: {},
        resume: { _, _ in },
        retryPage: { _, _, _ in },
        resumeAll: { _ in },
        restoreInterrupted: { _ in },
        delete: { _ in },
        deleteAll: {},
        invalidatePage: { _, _, _, _ in },
        localImageSnapshot: { _ in .empty }
    )
}

enum CacheClientKey: DependencyKey {
    static let liveValue = CacheClient.live
    static let previewValue = CacheClient.noop
    static let testValue = CacheClient.noop
}

extension DependencyValues {
    var cacheClient: CacheClient {
        get { self[CacheClientKey.self] }
        set { self[CacheClientKey.self] = newValue }
    }
}

struct DownloadGroupsClient {
    var updates: () async -> AsyncStream<Result<DownloadGroupLibrary, DownloadGroupError>>
    var mutate: (DownloadGroupMutation) async throws -> Void
}

extension DownloadGroupsClient: DependencyKey {
    static let liveValue = Self(
        updates: { await DownloadGroupStore.shared.updates() },
        mutate: { try await DownloadGroupStore.shared.mutate($0) }
    )
    static let testValue = Self(
        updates: { AsyncStream { $0.yield(.success(.init())); $0.finish() } },
        mutate: { _ in }
    )
    static let previewValue = testValue
}

extension DependencyValues {
    var downloadGroupsClient: DownloadGroupsClient {
        get { self[DownloadGroupsClient.self] }
        set { self[DownloadGroupsClient.self] = newValue }
    }
}

actor DownloadGroupStore {
    static let shared = DownloadGroupStore(
        fileURL: FileUtil.url(for: .applicationSupportDirectory)?
            .appendingPathComponent("DownloadGroups-v1.json")
    )

    private let fileURL: URL?
    private var library: DownloadGroupLibrary?
    private var continuations = [
        UUID: AsyncStream<Result<DownloadGroupLibrary, DownloadGroupError>>.Continuation
    ]()

    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    func snapshot() throws -> DownloadGroupLibrary {
        if let library { return library }
        guard let fileURL else { throw DownloadGroupError.storage }
        do {
            let loaded: DownloadGroupLibrary
            if FileManager.default.fileExists(atPath: fileURL.path) {
                loaded = try JSONDecoder().decode(
                    DownloadGroupLibrary.self, from: Data(contentsOf: fileURL)
                )
                let ids = Set(loaded.groups.map(\.id))
                guard loaded.schemaVersion == 1, ids.count == loaded.groups.count,
                      loaded.assignments.values.allSatisfy({ ids.contains($0) })
                else { throw DownloadGroupError.storage }
            } else {
                loaded = .init()
            }
            library = loaded
            return loaded
        } catch {
            // Never overwrite unreadable user metadata with an empty library.
            throw DownloadGroupError.storage
        }
    }

    func updates() -> AsyncStream<Result<DownloadGroupLibrary, DownloadGroupError>> {
        let result: Result<DownloadGroupLibrary, DownloadGroupError>
        do {
            result = .success(try snapshot())
        } catch {
            result = .failure(.storage)
        }
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuations[id] = continuation
            continuation.yield(result)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    func mutate(_ mutation: DownloadGroupMutation) throws {
        var updated = try snapshot()
        try updated.apply(mutation)
        guard let fileURL else { throw DownloadGroupError.storage }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
        } catch {
            throw DownloadGroupError.storage
        }
        library = updated
        continuations.values.forEach { $0.yield(.success(updated)) }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }
}

struct GalleryCacheOperation {
    let gid: String
    let id: UUID
    let options: CacheDownloadOptions
}

enum GalleryCacheOperationEvent {
    case progress(GalleryCacheItem)
    case finished(success: Bool)
}

private func startUserInitiatedCacheOperation(
    _ operation: GalleryCacheOperation?
) async {
    guard let operation else { return }
    await startUserInitiatedCacheOperations([operation])
}

private func startUserInitiatedCacheOperations(
    _ operations: [GalleryCacheOperation]
) async {
    guard !operations.isEmpty else { return }
    let fallbackOperations = await GalleryCacheBackgroundTaskCoordinator.shared.submit(
        operations
    )
    if !fallbackOperations.isEmpty {
        await GalleryCacheManager.shared.activate(fallbackOperations)
    }
}

private enum GalleryCacheManagerError: Error {
    case invalidMetadata
    case requestRejected(Int)
}

struct GalleryPageFailures: Error {
    let reasons: [Int: Error]
    var rejectedPage: Int?
}

private extension URL {
    var isCacheRemoteURL: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && host?.isEmpty == false
    }
}

private extension GalleryCacheItem {
    var canRefreshPageLinks: Bool {
        gallery.galleryURL?.isCacheRemoteURL == true && Int(id) != nil
    }
}

enum GalleryPageFile {
    fileprivate static func numberedFiles(
        in directoryURL: URL,
        pageCount: Int,
        zeroBased: Bool,
        accepting: (Int, String) -> Bool = { _, _ in true }
    ) -> [Int: String] {
        guard pageCount > 0,
              let directory = try? directoryURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              directory.isDirectory == true, directory.isSymbolicLink != true,
              let fileURLs = try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              )
        else { return [:] }

        let numbers = zeroBased ? 0...(pageCount - 1) : 1...pageCount
        var files = [Int: String]()
        for fileURL in fileURLs {
            guard JHenTaiCacheImporter.imageExtensions.contains(fileURL.pathExtension.lowercased()),
                  let number = Int(fileURL.deletingPathExtension().lastPathComponent),
                  numbers.contains(number)
            else { continue }
            let index = zeroBased ? number + 1 : number
            let name = fileURL.lastPathComponent
            guard accepting(index, name) else { continue }
            // Only candidates for the same page compete. Keep the first on a tie, like a stable sort.
            if let current = files[index], name.localizedStandardCompare(current) != .orderedAscending {
                continue
            }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true
            else { continue }
            files[index] = name
        }
        return files
    }

    static func destination(
        in directory: URL, item: GalleryCacheItem, index: Int, extension fileExtension: String
    ) throws -> URL {
        guard index > 0, index <= item.pageCount, item.pageFiles[index] == nil else {
            throw GalleryCacheManagerError.invalidMetadata
        }
        let zeroBased = FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(JHenTaiCacheImporter.metadataFileName).path
        )
        let number = zeroBased ? index - 1 : index
        var stem = String(format: "%0*d", max(String(item.pageCount).count, 3), number)
        // Extra leading zeros keep the number recoverable even without a manifest.
        while stem.count <= 32 {
            let name = "\(stem).\(fileExtension)"
            let url = directory.appendingPathComponent(name)
            if !item.pageFiles.values.contains(name), !FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            stem = "0" + stem
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

struct JHenTaiCacheImporter {
    static let metadataFileName = "metadata"
    static let imageExtensions = Set([
        "jpg", "jpeg", "png", "gif", "webp", "avif"
    ])

    static func importItem(
        from directoryURL: URL,
        maximumMetadataByteCount: Int
    ) -> GalleryCacheItem? {
        let metadataURL = directoryURL.appendingPathComponent(metadataFileName)
        guard let metadataValues = try? metadataURL.resourceValues(
            forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        ),
              metadataValues.isRegularFile == true,
              metadataValues.isSymbolicLink != true,
              let metadataSize = metadataValues.fileSize,
              metadataSize > 0,
              metadataSize <= maximumMetadataByteCount,
              let data = try? Data(contentsOf: metadataURL, options: .mappedIfSafe),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
              metadata.gallery.gid > 0,
              GalleryCacheItem.isValidPageCount(metadata.gallery.pageCount)
        else { return nil }

        let gid = String(metadata.gallery.gid)
        let category = category(from: metadata.gallery.category)
        let postedDate = date(from: metadata.gallery.publishTime) ?? .now
        let createdDate =
            date(from: metadata.gallery.insertTime)
            ?? (try? directoryURL.resourceValues(forKeys: [.creationDateKey]).creationDate)
            ?? postedDate
        let updatedDate =
            (try? directoryURL.resourceValues(
                forKeys: [.contentModificationDateKey]
            ).contentModificationDate)
            ?? createdDate
        let galleryURL =
            metadata.gallery.galleryURL.flatMap(URL.init(string:))
            ?? URL(
                string: "https://e-hentai.org/g/\(gid)/\(metadata.gallery.token)/"
            )
        let uploader = metadata.gallery.uploader ?? ""
        let pageFiles = importedPageFiles(
            in: directoryURL,
            pageCount: metadata.gallery.pageCount
        )
        let remoteURLs = remoteImageURLs(
            metadata.images,
            pageCount: metadata.gallery.pageCount,
            excluding: Set(pageFiles.keys),
            original: false
        )
        let originalURLs = remoteImageURLs(
            metadata.images,
            pageCount: metadata.gallery.pageCount,
            excluding: Set(pageFiles.keys),
            original: true
        )
        let gallery = Gallery(
            gid: gid,
            token: metadata.gallery.token,
            title: metadata.gallery.title,
            rating: 0,
            tags: [],
            category: category,
            uploader: uploader,
            pageCount: metadata.gallery.pageCount,
            postedDate: postedDate,
            coverURL: nil,
            galleryURL: galleryURL
        )
        let detail = GalleryDetail(
            gid: gid,
            title: metadata.gallery.title,
            isFavorited: false,
            visibility: .yes,
            rating: 0,
            userRating: 0,
            ratingCount: 0,
            category: category,
            language: .japanese,
            uploader: uploader,
            postedDate: postedDate,
            coverURL: nil,
            favoritedCount: 0,
            pageCount: metadata.gallery.pageCount,
            sizeCount: 0,
            sizeType: "",
            torrentCount: 0
        )
        let hasAllPages = pageFiles.count == metadata.gallery.pageCount
        return GalleryCacheItem(
            gallery: gallery,
            detail: detail,
            folderName: directoryURL.lastPathComponent,
            pageCount: metadata.gallery.pageCount,
            createdDate: createdDate,
            directoryIdentifier: UUID(),
            status: hasAllPages ? .completed : .paused,
            imageQuality: metadata.gallery.downloadOriginalImage == true
                ? .original
                : .standard,
            updatedDate: updatedDate,
            byteCount: byteCount(of: pageFiles, in: directoryURL),
            errorDescription: nil,
            coverFileName: pageFiles.min(by: { $0.key < $1.key })?.value,
            pageFiles: pageFiles,
            pageIdentifiers: Dictionary(
                uniqueKeysWithValues: pageFiles.keys.map { ($0, UUID()) }
            ),
            remoteImageURLs: remoteURLs,
            originalImageURLs: originalURLs
        )
    }

    static func importedPageFiles(
        in directoryURL: URL,
        pageCount: Int
    ) -> [Int: String] {
        GalleryPageFile.numberedFiles(in: directoryURL, pageCount: pageCount, zeroBased: true)
    }
}

private extension JHenTaiCacheImporter {
    struct Metadata: Decodable {
        let gallery: GalleryMetadata
        let images: [ImageMetadata?]

        enum CodingKeys: String, CodingKey {
            case gallery
            case images
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            gallery = try container.decode(GalleryMetadata.self, forKey: .gallery)
            if let encodedImages = try? container.decode(String.self, forKey: .images),
               let data = encodedImages.data(using: .utf8)
            {
                images = (try? JSONDecoder().decode([ImageMetadata?].self, from: data)) ?? []
            } else {
                images = (try? container.decode([ImageMetadata?].self, forKey: .images)) ?? []
            }
        }
    }

    struct GalleryMetadata: Decodable {
        let gid: Int
        let token: String
        let title: String
        let category: String
        let pageCount: Int
        let galleryURL: String?
        let uploader: String?
        let publishTime: String?
        let insertTime: String?
        let downloadOriginalImage: Bool?

        enum CodingKeys: String, CodingKey {
            case gid
            case token
            case title
            case category
            case pageCount
            case galleryURL = "galleryUrl"
            case uploader
            case publishTime
            case insertTime
            case downloadOriginalImage
        }
    }

    struct ImageMetadata: Decodable {
        let url: String?
        let originalImageURL: String?

        enum CodingKeys: String, CodingKey {
            case url
            case originalImageURL = "originalImageUrl"
        }
    }

    static func remoteImageURLs(
        _ images: [ImageMetadata?],
        pageCount: Int,
        excluding localIndices: Set<Int>,
        original: Bool
    ) -> [Int: URL] {
        var urls = [Int: URL]()
        for (offset, image) in images.prefix(pageCount).enumerated() {
            let index = offset + 1
            guard !localIndices.contains(index),
                  let string = original ? image?.originalImageURL : image?.url,
                  let url = URL(string: string),
                  url.isCacheRemoteURL
            else { continue }
            urls[index] = url
        }
        return urls
    }

    static func category(from value: String) -> Category {
        let normalized = value
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Category.allCases.first {
            $0.rawValue.caseInsensitiveCompare(normalized) == .orderedSame
        } ?? .misc
    }

    static func date(from value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let isoFormatter = ISO8601DateFormatter()
        if let date = isoFormatter.date(from: value) {
            return date
        }
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }

    static func byteCount(
        of pageFiles: [Int: String],
        in directoryURL: URL
    ) -> Int64 {
        pageFiles.values.reduce(into: 0) { count, fileName in
            let url = directoryURL.appendingPathComponent(fileName)
            let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            count += Int64(fileSize)
        }
    }
}

final class DownloadedCachePage: @unchecked Sendable {
    let index: Int
    let sourceURL: URL
    let response: URLResponse
    let temporaryFileURL: URL
    let byteCount: Int64
    let typeIdentifier: String?

    init(
        index: Int,
        sourceURL: URL,
        response: URLResponse,
        temporaryFileURL: URL,
        byteCount: Int64,
        typeIdentifier: String?
    ) {
        self.index = index
        self.sourceURL = sourceURL
        self.response = response
        self.temporaryFileURL = temporaryFileURL
        self.byteCount = byteCount
        self.typeIdentifier = typeIdentifier
    }

    deinit {
        try? FileManager.default.removeItem(at: temporaryFileURL)
    }
}

struct GalleryPageDownloader {
    let session: URLSession
    let concurrency: Int
    private static let maximumPasses = 3
    private var failureLimit: Int { max(8, concurrency * 2) }

    private enum Source: Sendable {
        case direct(URL, URL?)
        case normal(URL, skip: String? = nil)
        case mpv(gid: Int, key: String, imageKey: String, skip: String? = nil)
    }

    private enum Outcome {
        case downloaded(DownloadedCachePage)
        case failed(Int, Error, Source?)
    }

    struct ResolvedPage: Sendable {
        let index: Int
        let image: URL
        let original: URL?
    }

    // Publish each usable page immediately, even when a neighboring server stalls.
    func resolveReaderPages(
        _ thumbnails: [Int: URL], startingAt index: Int,
        onPage: (ResolvedPage) async -> Void
    ) async throws {
        let ordered = thumbnails.sorted { abs($0.key - index) < abs($1.key - index) }
        var iterator = ordered.makeIterator()
        try await withThrowingTaskGroup(of: ResolvedPage?.self) { group in
            var running = 0
            var received = false
            while true {
                try Task.checkCancellation()
                while running < concurrency, let (page, url) = iterator.next() {
                    group.addTask {
                        do {
                            let request = URLRequest(url: url, timeoutInterval: 20)
                            let data = try await fetchData(request, attempts: 2)
                            let doc = try Kanna.HTML(html: data, encoding: .utf8)
                            let (_, image, original) = try Parser.parseGalleryNormalImageURL(doc: doc, index: page)
                            return ResolvedPage(index: page, image: image, original: original)
                        } catch {
                            try Task.checkCancellation()
                            if Self.isTerminal(error) { throw error }
                            return nil
                        }
                    }
                    running += 1
                }
                guard let result = try await group.next() else { break }
                running -= 1
                if let result {
                    try Task.checkCancellation()
                    received = true
                    await onPage(result)
                }
            }
            if !received { throw AppError.notFound }
        }
    }

    func downloadMissingPages(
        of item: GalleryCacheItem,
        store: (DownloadedCachePage) async throws -> Void
    ) async throws {
        guard GalleryCacheItem.isValidPageCount(item.pageCount), concurrency > 0 else {
            throw GalleryCacheManagerError.invalidMetadata
        }
        var pending = item.missingPages(only: item.retryPage)
        let canRefresh = item.canRefreshPageLinks
        var sources = [Int: Source]()
        for index in pending {
            if let url = item.remoteImageURLs[index], url.isCacheRemoteURL {
                sources[index] = .direct(url, item.originalImageURLs[index])
            } else if !canRefresh, item.imageQuality == .original,
                      let original = item.originalImageURLs[index], original.isCacheRemoteURL {
                sources[index] = .direct(original, nil)
            }
        }

        // Resolve short-lived image links only when a worker is ready to use them.
        for attempt in 0..<Self.maximumPasses {
            guard !pending.isEmpty else { return }
            try Task.checkCancellation()
            if attempt > 0 {
                try await Task.sleep(for: .milliseconds(500 * attempt))
            }
            var directoryError: AppError?
            if canRefresh {
                let missing = pending.filter { sources[$0] == nil }
                if !missing.isEmpty {
                    do {
                        try await resolveSources(for: missing, item: item, into: &sources)
                    } catch AppError.parseFailed {
                        // A malformed directory does not invalidate links already obtained.
                        // Drain those links once, without retrying the same broken catalog.
                        directoryError = .parseFailed
                    }
                }
            }
            let failures = try await downloadPass(
                indices: pending, sources: sources, item: item, directoryError: directoryError, store: store
            )
            guard !failures.isEmpty else { return }
            if directoryError != nil || attempt == Self.maximumPasses - 1 ||
                (!canRefresh && !failures.values.contains { $0.retry != nil }) {
                throw GalleryPageFailures(reasons: failures.mapValues { $0.error })
            }
            pending = pending.filter { failures[$0] != nil }
            for (index, failure) in failures {
                if case .direct = failure.retry, canRefresh {
                    sources[index] = nil
                } else {
                    sources[index] = failure.retry
                }
            }
        }
    }

    private func resolveSources(
        for indices: [Int], item: GalleryCacheItem, into sources: inout [Int: Source]
    ) async throws {
        guard let galleryURL = item.gallery.galleryURL, let gid = Int(item.id),
              let first = indices.first, let last = indices.last else { throw GalleryCacheManagerError.invalidMetadata }
        let wanted = Set(indices)
        let limit = max(item.pageCount / 5 + 5, 10)
        var highest = 0
        var pageNumber = 0
        var jumped = false
        while pageNumber < limit {
            try Task.checkCancellation()
            let thumbnails: [Int: URL]
            do {
                thumbnails = try await fetchThumbnailURLs(galleryURL: galleryURL, pageNumber: pageNumber)
            } catch AppError.parseFailed where jumped {
                // An estimated page may be past the end after a grid change.
                jumped = false
                pageNumber = 1
                continue
            }
            if let mpvURL = thumbnails.values.first(where: { URLClient.live.checkIfMPVURL($0) }) {
                let (key, imageKeys) = try await fetchMPVKeys(mpvURL: mpvURL)
                for index in indices {
                    if let imageKey = imageKeys[index] {
                        sources[index] = .mpv(gid: gid, key: key, imageKey: imageKey)
                    }
                }
                break
            }
            // A smaller grid can land before the target. Keep advancing from there;
            // a larger grid can overshoot it, in which case walk the skipped pages.
            let next = thumbnails.keys.max() ?? 0
            if jumped, thumbnails[first] == nil, next <= highest || next > first {
                jumped = false
                pageNumber = 1
                continue
            }
            guard next > highest else { break }
            highest = next
            for (index, url) in thumbnails where wanted.contains(index) {
                sources[index] = .normal(url)
            }
            if highest >= last { break }
            let estimate = (first - 1) / highest
            if pageNumber == 0, estimate > 1, estimate < limit {
                pageNumber = estimate
                jumped = true
            } else {
                jumped = false
                pageNumber += 1
            }
        }
    }

    private func downloadPass(
        indices: [Int],
        sources: [Int: Source],
        item: GalleryCacheItem,
        directoryError: AppError?,
        store: (DownloadedCachePage) async throws -> Void
    ) async throws -> [Int: (error: Error, retry: Source?)] {
        try await withThrowingTaskGroup(of: Outcome.self) { group in
            let quality = item.imageQuality
            let canRefresh = directoryError == nil && item.canRefreshPageLinks
            var failures = [Int: (error: Error, retry: Source?)]()
            var iterator = indices.makeIterator()
            var consecutiveFailures = 0
            var expiredBatch = false
            // Refill each freed slot immediately, even if another host is stalling.
            var running = 0
            while true {
                try Task.checkCancellation()
                while running < concurrency, let index = iterator.next() {
                    guard let source = sources[index] else {
                        failures[index] = (directoryError ?? AppError.notFound, nil)
                        continue
                    }
                    if canRefresh, expiredBatch, case .direct = source {
                        failures[index] = (URLError(.badServerResponse), source)
                        continue
                    }
                    group.addTask {
                        do {
                            return try await download(index: index, source: source, quality: quality)
                        } catch {
                            try Task.checkCancellation()
                            if case GalleryCacheManagerError.requestRejected = error {
                                return .failed(index, error, source)
                            }
                            if Self.isTerminal(error) { throw error }
                            return .failed(index, error, source)
                        }
                    }
                    running += 1
                }
                guard let outcome = try await group.next() else { break }
                running -= 1
                try Task.checkCancellation()
                switch outcome {
                case .downloaded(let page):
                    try await store(page)
                    consecutiveFailures = 0
                case .failed(let index, let error, let retry):
                    failures[index] = (error, retry)
                    if case GalleryCacheManagerError.requestRejected = error {
                        throw GalleryPageFailures(reasons: failures.mapValues { $0.error }, rejectedPage: index)
                    }
                    consecutiveFailures += 1
                    if consecutiveFailures >= failureLimit {
                        // Without a gallery, spend the retry budget on unseen links
                        // instead of fetching the same expired prefix three times.
                        guard case .direct = retry, consecutiveFailures < failureLimit * Self.maximumPasses else {
                            throw GalleryPageFailures(reasons: failures.mapValues { $0.error })
                        }
                        expiredBatch = true
                        if canRefresh { consecutiveFailures = 0 }
                    }
                }
            }
            if expiredBatch && !canRefresh {
                throw GalleryPageFailures(reasons: failures.mapValues { $0.error })
            }
            return failures
        }
    }

    private func download(
        index: Int, source: Source, quality: CacheImageQuality
    ) async throws -> Outcome {
        try Task.checkCancellation()
        let standard: URL
        let original: URL?
        let retry: Source
        switch source {
        case .direct(let url, let originalURL):
            (standard, original) = (url, originalURL)
            retry = source
        case .normal(let thumbnail, let skip):
            let url = skip.map { thumbnail.appending(queryItems: [.skipServerIdentifier: $0]) } ?? thumbnail
            let data = try await fetchData(URLRequest(url: url))
            let document = try Kanna.HTML(html: data, encoding: .utf8)
            (_, standard, original) = try Parser.parseGalleryNormalImageURL(doc: document, index: index)
            retry = .normal(thumbnail, skip: try? Parser.parseSkipServerIdentifier(doc: document))
        case .mpv(let gid, let key, let imageKey, let skip):
            let server: String?
            (standard, original, server) = try await fetchMPVImageURL(
                gid: gid, index: index, mpvKey: key, mpvImageKey: imageKey, skip: skip
            )
            retry = .mpv(gid: gid, key: key, imageKey: imageKey, skip: server)
        }

        if quality == .original, let original, original != standard {
            do {
                return .downloaded(try await Self.downloadFile(index: index, url: original, session: session))
            } catch {
                try Task.checkCancellation()
                if Self.isTerminal(error) { throw error }
            }
        }
        do {
            return .downloaded(try await Self.downloadFile(index: index, url: standard, session: session))
        } catch {
            try Task.checkCancellation()
            if Self.isTerminal(error) { throw error }
            return .failed(index, error, retry)
        }
    }

    private static func isTerminal(_ error: Error) -> Bool {
        if case GalleryCacheManagerError.requestRejected = error { return true }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff,
                 .cannotWriteToFile, .cannotCreateFile, .cancelled:
                return true
            default:
                return false
            }
        }
        return (error as? CocoaError)?.code == .fileWriteOutOfSpace
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 200..<300: return
        case 401, 429, 509: throw GalleryCacheManagerError.requestRejected(http.statusCode)
        default: throw URLError(.badServerResponse)
        }
    }

    static func downloadFile(
        index: Int,
        url: URL,
        session: URLSession
    ) async throws -> DownloadedCachePage {
        try Task.checkCancellation()
        guard url.isCacheRemoteURL else { throw URLError(.badURL) }
        let (temporaryFileURL, response) = try await session.download(from: url)
        var transfersTemporaryFileOwnership = false
        defer {
            if !transfersTemporaryFileOwnership {
                try? FileManager.default.removeItem(at: temporaryFileURL)
            }
        }
        try Task.checkCancellation()
        try validate(response)
        guard let resourceValues = try? temporaryFileURL.resourceValues(
            forKeys: [.fileSizeKey, .isRegularFileKey]
        ),
              resourceValues.isRegularFile == true,
              let fileSize = resourceValues.fileSize,
              fileSize > 0
        else { throw AppError.notFound }
        guard response.mimeType?.lowercased().hasPrefix("image/") != false,
              let source = CGImageSourceCreateWithURL(temporaryFileURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatus(source) == .statusComplete
        else { throw URLError(.cannotDecodeContentData) }
        let download = DownloadedCachePage(
            index: index,
            sourceURL: url,
            response: response,
            temporaryFileURL: temporaryFileURL,
            byteCount: Int64(fileSize),
            typeIdentifier: CGImageSourceGetType(source) as String?
        )
        transfersTemporaryFileOwnership = true
        return download
    }

    private func fetchThumbnailURLs(
        galleryURL: URL,
        pageNumber: Int
    ) async throws -> [Int: URL] {
        let url = URLUtil.detailPage(url: galleryURL, pageNum: pageNumber)
        let data = try await fetchData(URLRequest(url: url), attempts: 3)
        let document = try Kanna.HTML(html: data, encoding: .utf8)
        return try Parser.parseThumbnailURLs(doc: document)
    }

    private func fetchMPVKeys(
        mpvURL: URL
    ) async throws -> (String, [Int: String]) {
        let data = try await fetchData(URLRequest(url: mpvURL), attempts: 3)
        let document = try Kanna.HTML(html: data, encoding: .utf8)
        return try Parser.parseMPVKeys(doc: document)
    }

    private func fetchMPVImageURL(
        gid: Int,
        index: Int,
        mpvKey: String,
        mpvImageKey: String,
        skip: String?
    ) async throws -> (URL, URL?, String?) {
        var params: [String: Any] = [
            "method": "imagedispatch",
            "gid": gid,
            "page": index,
            "imgkey": mpvImageKey,
            "mpvkey": mpvKey
        ]
        if let skip { params["nl"] = skip }
        var request = URLRequest(url: Defaults.URL.api)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: params)

        let data = try await fetchData(request)
        guard let dictionary = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let imageURLString = dictionary["i"] as? String,
              let imageURL = URL(string: imageURLString)
        else { throw AppError.parseFailed }

        let originalImageURL = (dictionary["lf"] as? String).map {
            Defaults.URL.host.appendingPathComponent($0)
        }
        let server = (dictionary["s"] as? String) ?? (dictionary["s"] as? Int)?.description
        return (imageURL, originalImageURL, server)
    }

    private func fetchData(_ request: URLRequest, attempts: Int = 1) async throws -> Data {
        guard request.url?.isCacheRemoteURL == true else { throw URLError(.badURL) }
        for attempt in 1...attempts {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                try Self.validate(response)
                guard !data.isEmpty else { throw AppError.notFound }
                return data
            } catch {
                try Task.checkCancellation()
                if attempt == attempts || Self.isTerminal(error) { throw error }
                try await Task.sleep(for: .milliseconds(500 * attempt))
            }
        }
        throw AppError.notFound
    }
}

private struct GalleryCacheTask {
    let generation: UUID
    let operationID: UUID
    let options: CacheDownloadOptions
    let task: Task<Void, Never>
}

private struct ManagedCacheDirectory {
    let url: URL
    let directoryIdentifier: UUID
    let fileResourceIdentifier: AnyHashable?
    let createdByCurrentManager: Bool
}

struct GalleryCacheDirectoryFingerprint: Codable, Equatable {
    struct FileFingerprint: Codable, Equatable {
        let modificationDate: Date?
        let byteCount: Int?
    }

    let creationDate: Date?
    let modificationDate: Date?
    let manifest: FileFingerprint?
    let jHenTaiMetadata: FileFingerprint?

    static func capture(at directoryURL: URL) -> Self? {
        captureDirectory(at: directoryURL, includingIdentity: false)?.fingerprint
    }

    fileprivate static func captureDirectory(
        at directoryURL: URL, includingIdentity: Bool
    ) -> (fingerprint: Self, identifier: AnyHashable?)? {
        var directoryURL = directoryURL
        directoryURL.removeAllCachedResourceValues()
        var keys: Set<URLResourceKey> = [
            .creationDateKey, .contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey
        ]
        if includingIdentity { keys.insert(.fileResourceIdentifierKey) }
        guard let directoryValues = try? directoryURL.resourceValues(forKeys: keys),
              directoryValues.isDirectory == true,
              directoryValues.isSymbolicLink != true
        else { return nil }

        let fingerprint = Self(
            creationDate: directoryValues.creationDate,
            modificationDate: directoryValues.contentModificationDate,
            manifest: fileFingerprint(
                at: directoryURL.appendingPathComponent(
                    GalleryCacheItem.manifestFileName, isDirectory: false
                )
            ),
            jHenTaiMetadata: fileFingerprint(
                at: directoryURL.appendingPathComponent(
                    JHenTaiCacheImporter.metadataFileName, isDirectory: false
                )
            )
        )
        return (fingerprint, directoryValues.fileResourceIdentifier as? AnyHashable)
    }

    fileprivate static func fileFingerprint(at fileURL: URL) -> FileFingerprint? {
        var fileURL = fileURL
        fileURL.removeAllCachedResourceValues()
        guard let values = try? fileURL.resourceValues(
            forKeys: [
                .contentModificationDateKey,
                .fileSizeKey,
                .isRegularFileKey,
                .isSymbolicLinkKey
            ]
        ),
              values.isRegularFile == true,
              values.isSymbolicLink != true
        else { return nil }
        return .init(
            modificationDate: values.contentModificationDate,
            byteCount: values.fileSize
        )
    }
}

struct GalleryCacheLibraryIndex: Codable, Equatable {
    struct DirectoryEntry: Codable, Equatable {
        let fingerprint: GalleryCacheDirectoryFingerprint
        var item: GalleryCacheItem

        var persisted: Self {
            var copy = self
            copy.item.remoteImageURLs.removeAll()
            copy.item.originalImageURLs.removeAll()
            if copy.item.status.isActive {
                copy.item.status = .paused
            }
            return copy
        }

        func matchesStoredSummary(_ previous: Self) -> Bool {
            guard fingerprint == previous.fingerprint, !item.status.isActive else { return false }
            return persisted.item == previous.item && item.gallery.hasSameContent(as: previous.item.gallery)
        }
    }

    // Only the rebuildable index uses dense pages. The user-visible manifests
    // keep their original dictionaries, including sparse and legacy mappings.
    private enum StoredEntry: Codable {
        case mapped(entry: DirectoryEntry)
        case dense(summary: DirectoryEntry, files: [String], identifiers: Data)

        init(_ entry: DirectoryEntry) {
            let item = entry.item
            guard GalleryCacheItem.isValidPageCount(item.pageCount),
                  item.pageFiles.count == item.pageCount,
                  let identifiers = item.pageIdentifiers, identifiers.count == item.pageCount
            else { self = .mapped(entry: entry); return }

            var names = [String]()
            names.reserveCapacity(item.pageCount)
            var bytes = Data(capacity: item.pageCount * 16)
            for page in 1...item.pageCount {
                guard let name = item.pageFiles[page], let identifier = identifiers[page]
                else { self = .mapped(entry: entry); return }
                names.append(name)
                withUnsafeBytes(of: identifier.uuid) { bytes.append(contentsOf: $0) }
            }
            var summary = entry
            summary.item.pageFiles = [:]
            summary.item.pageIdentifiers = nil
            self = .dense(summary: summary, files: names, identifiers: bytes)
        }

        func unpack() throws -> DirectoryEntry {
            switch self {
            case .mapped(let entry):
                return entry
            case .dense(let summary, let files, let bytes):
                let count = summary.item.pageCount
                guard GalleryCacheItem.isValidPageCount(count), files.count == count,
                      bytes.count == count * 16, summary.item.pageFiles.isEmpty,
                      summary.item.pageIdentifiers == nil
                else { throw GalleryCacheManagerError.invalidMetadata }

                var names = [Int: String](minimumCapacity: count)
                var identifiers = [Int: UUID](minimumCapacity: count)
                // UUID.uuid is the 16 octets in UUID order, not a native-endian integer.
                bytes.withUnsafeBytes { raw in
                    for offset in files.indices {
                        names[offset + 1] = files[offset]
                        let bytes = raw.loadUnaligned(fromByteOffset: offset * 16, as: uuid_t.self)
                        identifiers[offset + 1] = UUID(uuid: bytes)
                    }
                }
                var entry = summary
                entry.item.pageFiles = names
                entry.item.pageIdentifiers = identifiers
                return entry
            }
        }
    }

    // v2 and later store Date's native reference interval. Converting to Unix
    // seconds rounded file timestamps, making unchanged directories look edited.
    static let currentSchemaVersion = 3
    private enum CodingKeys: CodingKey { case schemaVersion, directories }

    let schemaVersion: Int
    var directories: [String: DirectoryEntry]

    init(directories: [String: DirectoryEntry]) {
        schemaVersion = Self.currentSchemaVersion
        self.directories = directories
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
        switch schemaVersion {
        case 1, 2:
            directories = try fields.decode([String: DirectoryEntry].self, forKey: .directories)
        case Self.currentSchemaVersion:
            directories = try fields.decode([String: StoredEntry].self, forKey: .directories)
                .mapValues { try $0.unpack() }
        default:
            throw GalleryCacheManagerError.invalidMetadata
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try fields.encode(directories.mapValues(StoredEntry.init), forKey: .directories)
    }
}

struct GalleryCacheLibraryIndexStore {
    let fileURL: URL
    let maximumByteCount: Int

    private struct CurrentIndex: Decodable {
        enum VersionError: Error { case legacy, unsupported }
        enum CodingKeys: CodingKey { case schemaVersion }
        let value: GalleryCacheLibraryIndex

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            switch try fields.decode(Int.self, forKey: .schemaVersion) {
            case 2, GalleryCacheLibraryIndex.currentSchemaVersion:
                value = try GalleryCacheLibraryIndex(from: decoder)
            case 1: throw VersionError.legacy
            default: throw VersionError.unsupported
            }
        }
    }

    func load() -> GalleryCacheLibraryIndex? {
        var url = fileURL
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(
            forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        ),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize,
              fileSize > 0,
              fileSize <= maximumByteCount,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count == fileSize
        else { return nil }

        let decoder = JSONDecoder()
        // Parse the large JSON buffer only once for the current format.
        do {
            return try decoder.decode(CurrentIndex.self, from: data).value
        } catch CurrentIndex.VersionError.legacy {
            decoder.dateDecodingStrategy = .secondsSince1970
            return try? decoder.decode(GalleryCacheLibraryIndex.self, from: data)
        } catch {
            return nil
        }
    }

    func save(_ index: GalleryCacheLibraryIndex) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(index)
        guard data.count <= maximumByteCount else {
            throw GalleryCacheManagerError.invalidMetadata
        }
        try data.write(to: fileURL, options: .atomic)
    }
}

private final class GalleryCacheDirectoryPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        let queue = OperationQueue()
        queue.name = "app.ehpanda.cache-directory-presenter"
        queue.maxConcurrentOperationCount = 1
        presentedItemOperationQueue = queue
        super.init()
    }

    func presentedItemDidChange() {
        onChange()
    }

    func presentedSubitemDidAppear(at url: URL) {
        onChange()
    }

    func presentedSubitemDidChange(at url: URL) {
        onChange()
    }

    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) {
        onChange()
    }

    func accommodatePresentedSubitemDeletion(
        at url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        onChange()
        completionHandler(nil)
    }
}

private enum ManagedCacheDirectoryResolution {
    case target(ManagedCacheDirectory)
    case gone
    case conflict
}

actor GalleryCacheManager {
    static let shared = GalleryCacheManager()
    private init() {}
    private static let maximumManifestByteCount = 16 * 1024 * 1024
    private static let maximumLibraryIndexByteCount = 64 * 1024 * 1024

    private var didLoadItems = false
    private var didReconcileLibrary = false
    private var storedItems = [String: GalleryCacheItem]()
    private var indexedDirectories = [
        String: GalleryCacheLibraryIndex.DirectoryEntry
    ]()
    private var tasks = [String: GalleryCacheTask]()
    private var retiringGIDs = Set<String>()
    private var preemptingGIDs = Set<String>()
    private var prioritizedOperationIDs = Set<UUID>()
    private var pendingGIDs = [String]()
    private var monitor: NWPathMonitor?
    private var connectivity: DownloadConnectivity?
    private var cellularAllowed: Bool?

    func setCellularAccess(_ allowed: Bool) {
        cellularAllowed = allowed
        for (gid, option) in pendingOptions {
            pendingOptions[gid] = option.replacingAccess(allowed)
        }
        updateConnectivity(connectivity)
    }

    private func updateConnectivity(_ path: DownloadConnectivity?, source: NWPathMonitor? = nil) {
        if let source, monitor !== source { return }
        connectivity = path
        for (gid, running) in tasks where !retiringGIDs.contains(gid) && !preemptingGIDs.contains(gid) {
            let options = running.options.replacingAccess(cellularAllowed ?? running.options.allowsCellularAccess)
            if path?.permits(options) == false || options != running.options {
                preemptingGIDs.insert(gid)
                pendingGIDs.removeAll { $0 == gid }
                pendingGIDs.insert(gid, at: 0)
                pendingOptions[gid] = options
                running.task.cancel()
            }
        }
        publish()
        scheduleNext()
    }

    nonisolated static func prioritizing(_ ids: [String], in pending: [String]) -> [String] {
        let available = Set(pending)
        var seen = Set<String>()
        return (ids + pending).filter { available.contains($0) && seen.insert($0).inserted }
    }

    func reorderWaiting(_ ids: [String]) {
        pendingGIDs = Self.prioritizing(ids, in: pendingGIDs)
        publish()
    }
    private var pendingOptions = [String: CacheDownloadOptions]()
    private var operationIDsByGID = [String: UUID]()
    private var operationGIDsByID = [UUID: String]()
    private var operationOutcomes = [UUID: Bool]()
    private var discardedOutcomeOperationIDs = Set<UUID>()
    private var operationContinuations = [
        UUID: [UUID: AsyncStream<GalleryCacheOperationEvent>.Continuation]
    ]()
    // Only readers need page URLs, not every book in the library index.
    private var localImageURLsByGID = [String: [Int: URL]]()
    private var persistedIndexFingerprint: GalleryCacheDirectoryFingerprint.FileFingerprint?
    private var managedDirectoriesByGID = [String: [URL: ManagedCacheDirectory]]()
    private var needsRefresh = false
    private var deferredManualGIDs = Set<String>()
    // A queued book may checkpoint its manifest before the next reconciliation.
    private var editedPageIDs = [String: Set<UUID>]()
    private var continuations = [UUID: AsyncStream<[GalleryCacheItem]>.Continuation]()
    private var itemContinuations = [String: [UUID: AsyncStream<GalleryCacheItem?>.Continuation]]()
    private var directoryPresenter: GalleryCacheDirectoryPresenter?
    private var directoryRefreshTask: Task<Void, Never>?
    private var libraryIndexWriteTask: Task<Void, Never>?

    func allItems() -> [GalleryCacheItem] {
        loadItemsIfNeeded()
        return sortedItems
    }

    func item(gid: String) -> GalleryCacheItem? {
        loadItemsIfNeeded()
        return storedItems[gid]
    }

    func item(for operation: GalleryCacheOperation) -> GalleryCacheItem? {
        loadItemsIfNeeded()
        guard operationIDsByGID[operation.gid] == operation.id,
              operationGIDsByID[operation.id] == operation.gid,
              operationOutcomes[operation.id] == nil,
              let item = storedItems[operation.gid],
              item.status == .queued
        else { return nil }
        return item
    }

    func items(
        for operations: [GalleryCacheOperation]
    ) -> [(GalleryCacheOperation, GalleryCacheItem)] {
        loadItemsIfNeeded()
        var operationIDs = Set<UUID>()
        return operations.compactMap { operation in
            guard operationIDs.insert(operation.id).inserted,
                  let item = item(for: operation)
            else { return nil }
            return (operation, item)
        }
    }

    func discardOperationOutcomes(operationIDs: Set<UUID>) {
        for operationID in operationIDs {
            if operationOutcomes.removeValue(forKey: operationID) == nil,
               operationGIDsByID[operationID] != nil
            {
                discardedOutcomeOperationIDs.insert(operationID)
            }
        }
    }

    func localImageSnapshot(gid: String) -> GalleryCacheImageSnapshot {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return .empty }
        guard let item = storedItems[gid] else { return .empty }
        guard let directory = try? verifiedDirectoryURL(gid: gid) else {
            if tasks.isEmpty {
                refresh()
            } else {
                needsRefresh = true
            }
            return .empty
        }
        let storedPageIdentifiers = item.pageIdentifiers ?? [:]
        let urls: [Int: URL]
        if let cached = localImageURLsByGID[gid] {
            urls = cached
        } else {
            var pages = [Int: URL](minimumCapacity: storedPageIdentifiers.count)
            for index in storedPageIdentifiers.keys {
                pages[index] = item.managedPageURL(index, in: directory)
            }
            if localImageURLsByGID.count >= 4, let evicted = localImageURLsByGID.keys.first {
                localImageURLsByGID.removeValue(forKey: evicted)
            }
            localImageURLsByGID[gid] = pages
            urls = pages
        }
        return .init(
            directoryIdentifier: item.directoryIdentifier,
            pageIdentifiers: urls.count == storedPageIdentifiers.count
                ? storedPageIdentifiers : storedPageIdentifiers.filter { urls[$0.key] != nil },
            urls: urls
        )
    }

    func updates() -> AsyncStream<[GalleryCacheItem]> {
        loadItemsIfNeeded()
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuations[id] = continuation
            continuation.yield(sortedItems)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id: id) }
            }
        }
    }

    func itemUpdates(gid: String) -> AsyncStream<GalleryCacheItem?> {
        loadItemsIfNeeded()
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            itemContinuations[gid, default: [:]][id] = continuation
            // A missing book is a real value, not the end of the subscription.
            continuation.yield(itemSnapshot(gid: gid))
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeItemContinuation(gid: gid, id: id) }
            }
        }
    }

    private func removeItemContinuation(gid: String, id: UUID) {
        itemContinuations[gid]?.removeValue(forKey: id)
        if itemContinuations[gid]?.isEmpty == true {
            itemContinuations.removeValue(forKey: gid)
        }
    }

    func operationUpdates(
        for operation: GalleryCacheOperation
    ) -> AsyncStream<GalleryCacheOperationEvent> {
        loadItemsIfNeeded()
        let continuationID = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            var currentItem: GalleryCacheItem?
            if operationIDsByGID[operation.gid] == operation.id,
               let item = storedItems[operation.gid]
            {
                currentItem = item
                continuation.yield(.progress(item))
            }
            if let success = operationOutcomes.removeValue(forKey: operation.id) {
                continuation.yield(.finished(success: success))
                continuation.finish()
                return
            }
            if currentItem?.isComplete == true {
                continuation.yield(.finished(success: true))
                continuation.finish()
                return
            }
            guard operationGIDsByID[operation.id] == operation.gid else {
                continuation.yield(.finished(success: false))
                continuation.finish()
                return
            }
            operationContinuations[operation.id, default: [:]][continuationID] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeOperationContinuation(
                        operationID: operation.id,
                        continuationID: continuationID
                    )
                }
            }
        }
    }

    @discardableResult
    func refresh(manual: Bool = false) -> Bool {
        loadItemsIfNeeded()
        let busy = Set(tasks.keys).union(pendingGIDs).union(operationGIDsByID.values)
        needsRefresh = !busy.isEmpty
        if manual { deferredManualGIDs.formUnion(busy) }
        guard manual || busy.isEmpty else { return false }
        guard reconcileLibrary(preserving: busy) else { return false }
        deferredManualGIDs.formIntersection(busy)
        if !editedPageIDs.isEmpty { editedPageIDs = editedPageIDs.filter { busy.contains($0.key) } }
        publish()
        return true
    }

    func enqueue(
        gallery: Gallery,
        detail: GalleryDetail,
        options: CacheDownloadOptions
    ) -> GalleryCacheOperation? {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return nil }
        if var item = storedItems[gallery.id] {
            guard isValidMetadata(item), !item.isComplete else { return nil }
            if item.pageFiles.isEmpty && !item.status.isActive {
                item.imageQuality = options.imageQuality
                storedItems[gallery.id] = item
            }
            return prepareOperation(
                gid: gallery.id,
                options: optionsForExistingItem(item, fallback: options)
            )
        }

        let pageCount = detail.pageCount > 0 ? detail.pageCount : gallery.pageCount
        guard isValidGalleryID(gallery.id),
              detail.gid == gallery.id,
              GalleryCacheItem.isValidPageCount(pageCount)
        else { return nil }
        var cachedGallery = gallery
        cachedGallery.pageCount = pageCount
        let now = Date()
        let item = GalleryCacheItem(
            gallery: cachedGallery,
            detail: detail,
            folderName: availableFolderName(
                gid: cachedGallery.id,
                title: detail.jpnTitle ?? detail.title
            ),
            pageCount: pageCount,
            createdDate: now,
            directoryIdentifier: UUID(),
            status: .queued,
            imageQuality: options.imageQuality,
            updatedDate: now,
            byteCount: 0,
            errorDescription: nil,
            coverFileName: nil,
            pageFiles: [:],
            pageIdentifiers: [:],
            remoteImageURLs: [:],
            originalImageURLs: [:]
        )
        storedItems[gallery.id] = item
        return prepareOperation(gid: gallery.id, options: options)
    }

    @discardableResult
    func pause(gid: String, expectedOperationID: UUID? = nil) -> UUID? {
        loadItemsIfNeeded()
        if let expectedOperationID,
           operationIDsByGID[gid] != expectedOperationID
        {
            return nil
        }
        guard var item = storedItems[gid], item.status.isActive else { return nil }
        let operationID = operationIDsByGID[gid]
        item.status = .paused
        item.resumeOnLaunch = expectedOperationID != nil
        item.updatedDate = .now
        storedItems[gid] = item
        removePending(gid: gid)
        preemptingGIDs.remove(gid)
        let runningOperationID = tasks[gid]?.operationID
        if let cacheTask = tasks[gid], cacheTask.operationID == operationID {
            retiringGIDs.insert(gid)
            cacheTask.task.cancel()
        }
        if let error = persist(gid: gid) {
            recordPersistenceFailure(error, gid: gid)
        }
        publish(changedGID: gid)
        if let operationID, runningOperationID != operationID {
            finishOperation(operationID, success: false)
        }
        scheduleNext()
        return operationID
    }

    func resume(gid: String, options: CacheDownloadOptions, page: Int? = nil) -> GalleryCacheOperation? {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return nil }
        guard let item = storedItems[gid], isValidMetadata(item), !item.isComplete else {
            return nil
        }
        if let page, item.status.isActive || item.missingPages(only: page).isEmpty { return nil }
        return prepareOperation(
            gid: gid,
            options: optionsForExistingItem(item, fallback: options), page: page
        )
    }

    @discardableResult
    func pauseAll() -> [UUID] {
        loadItemsIfNeeded()
        let activeIDs = storedItems.values.filter(\.status.isActive).map(\.id)
        let operationIDs = activeIDs.compactMap { operationIDsByGID[$0] }
        let runningOperationIDs = Set(tasks.values.map(\.operationID))
        pendingGIDs.removeAll()
        pendingOptions.removeAll()
        preemptingGIDs.removeAll()
        for (gid, cacheTask) in tasks {
            retiringGIDs.insert(gid)
            cacheTask.task.cancel()
        }
        for gid in activeIDs {
            guard var item = storedItems[gid] else { continue }
            item.status = .paused
            item.resumeOnLaunch = false
            item.updatedDate = .now
            storedItems[gid] = item
            if let error = persist(gid: gid) {
                recordPersistenceFailure(error, gid: gid)
            }
        }
        publish()
        for operationID in operationIDs where !runningOperationIDs.contains(operationID) {
            finishOperation(operationID, success: false)
        }
        scheduleNext()
        return operationIDs
    }

    func resumeAll(options: CacheDownloadOptions) -> [GalleryCacheOperation] {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return [] }
        let items = storedItems.values.filter {
            isValidMetadata($0) && !$0.isComplete && !$0.status.isActive
        }.sorted { $0.updatedDate < $1.updatedDate }
        guard !items.isEmpty else { return [] }
        // Prepare every manifest before sorting and publishing the updated library once.
        let operations = items.compactMap { item in
            prepareOperation(
                gid: item.id,
                options: optionsForExistingItem(item, fallback: options),
                publishChange: false
            )
        }
        publish()
        return operations
    }

    func restoreInterrupted(options: CacheDownloadOptions) {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return }
        let items = storedItems.values.filter {
            isValidMetadata($0) && $0.shouldRestore
        }.sorted { $0.updatedDate < $1.updatedDate }
        guard !items.isEmpty else { return }
        for item in items {
            let options = optionsForExistingItem(item, fallback: options)
            if let operation = prepareOperation(
                gid: item.id, options: options, page: item.retryPage, publishChange: false
            ) {
                queue(operation)
            }
        }
        publish()
        scheduleNext()
    }

    func invalidatePage(
        gid: String,
        index: Int,
        directoryIdentifier: UUID,
        pageIdentifier: UUID
    ) {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return }
        guard var item = storedItems[gid],
              item.directoryIdentifier == directoryIdentifier,
              item.pageIdentifiers?[index] == pageIdentifier,
              (1...item.pageCount).contains(index),
              item.pageFiles[index] != nil
        else { return }

        // A reader can fail before the debounced Files notification arrives.
        // Never apply an old failure to a different directory entry or manifest.
        guard let directoryURL = try? verifiedDirectoryURL(gid: gid),
              let fingerprint = indexedDirectories[item.folderName]?.fingerprint,
              let fileURL = item.managedPageURL(index, in: directoryURL),
              fileURL.deletingLastPathComponent() == directoryURL else {
            _ = refresh(manual: true)
            return
        }
        guard editedPageIDs[gid]?.contains(pageIdentifier) != true else { return }
        let directoryChanged = GalleryCacheDirectoryFingerprint.capture(at: directoryURL) != fingerprint
        // Editing a file in place need not change the directory or the file's mtime.
        // Pin the parent for both checks and deletion, and never traverse a replacement link.
        let descriptor = open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        let name = fileURL.lastPathComponent
        var info = stat()
        if fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, !directoryChanged,
                  let date = fingerprint.modificationDate, !Self.changed(info, after: date) else {
                editedPageIDs[gid, default: []].insert(pageIdentifier)
                deferredManualGIDs.insert(gid)
                _ = refresh(manual: true)
                return
            }
            guard unlinkat(descriptor, name, 0) == 0 || errno == ENOENT else { return }
        } else if errno != ENOENT || directoryChanged {
            _ = refresh(manual: true)
            return
        }
        item.pageFiles.removeValue(forKey: index)
        item.pageIdentifiers?.removeValue(forKey: index)
        localImageURLsByGID[gid]?.removeValue(forKey: index)
        if item.status == .completed {
            item.status = .paused
            item.resumeOnLaunch = nil
        }
        item.byteCount = byteCount(of: item)
        item.updatedDate = .now
        storedItems[gid] = item
        if let error = persist(gid: gid) {
            recordPersistenceFailure(error, gid: gid)
        }
        publish(changedGID: gid)
    }

    @discardableResult
    func delete(gid: String) -> UUID? {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return nil }
        let operationID = operationIDsByGID.removeValue(forKey: gid)
        let runningOperationID = tasks[gid]?.operationID
        removePending(gid: gid)
        preemptingGIDs.remove(gid)
        if let task = tasks[gid]?.task {
            retiringGIDs.insert(gid)
            task.cancel()
        }
        let managedDirectories = managedDirectoriesByGID[gid].map {
            Array($0.values)
        } ?? []
        let didRemoveAll = removeManagedDirectories(managedDirectories, gid: gid)
        if didRemoveAll {
            storedItems.removeValue(forKey: gid)
            localImageURLsByGID.removeValue(forKey: gid)
            managedDirectoriesByGID.removeValue(forKey: gid)
            removeIndexedDirectories(gid: gid)
        } else if var item = storedItems[gid] {
            item.status = .failed
            item.errorDescription = CocoaError(.fileWriteNoPermission).localizedDescription
            item.updatedDate = .now
            storedItems[gid] = item
            needsRefresh = true
        }
        publish()
        if let operationID, runningOperationID != operationID {
            finishOperation(operationID, success: false)
        }
        performDeferredRefreshIfPossible()
        scheduleNext()
        return operationID
    }

    @discardableResult
    func deleteAll() -> [UUID] {
        loadItemsIfNeeded()
        guard reconcileLibraryIfNeeded() else { return [] }
        let operationIDs = Array(operationIDsByGID.values)
        let runningOperationIDs = Set(tasks.values.map(\.operationID))
        operationIDsByGID.removeAll()
        pendingGIDs.removeAll()
        pendingOptions.removeAll()
        preemptingGIDs.removeAll()
        for (gid, cacheTask) in tasks {
            retiringGIDs.insert(gid)
            cacheTask.task.cancel()
        }
        for gid in Array(storedItems.keys) {
            let managedDirectories = managedDirectoriesByGID[gid].map {
                Array($0.values)
            } ?? []
            let didRemoveAll = removeManagedDirectories(managedDirectories, gid: gid)
            if didRemoveAll {
                storedItems.removeValue(forKey: gid)
                localImageURLsByGID.removeValue(forKey: gid)
                managedDirectoriesByGID.removeValue(forKey: gid)
                removeIndexedDirectories(gid: gid)
            } else if var item = storedItems[gid] {
                item.status = .failed
                item.errorDescription = CocoaError(.fileWriteNoPermission).localizedDescription
                item.updatedDate = .now
                storedItems[gid] = item
                needsRefresh = true
            }
        }
        prepareRootDirectory()
        publish()
        for operationID in operationIDs where !runningOperationIDs.contains(operationID) {
            finishOperation(operationID, success: false)
        }
        performDeferredRefreshIfPossible()
        scheduleNext()
        return operationIDs
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func removeOperationContinuation(
        operationID: UUID,
        continuationID: UUID
    ) {
        operationContinuations[operationID]?.removeValue(forKey: continuationID)
        if operationContinuations[operationID]?.isEmpty == true {
            operationContinuations.removeValue(forKey: operationID)
        }
    }

    private var sortedItems: [GalleryCacheItem] {
        Self.sortedItems(storedItems, pending: pendingGIDs, options: pendingOptions, connectivity: connectivity)
    }

    nonisolated static func sortedItems(
        _ items: [String: GalleryCacheItem],
        pending: [String],
        options: [String: CacheDownloadOptions],
        connectivity: DownloadConnectivity?
    ) -> [GalleryCacheItem] {
        let positions = Dictionary(pending.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        // Sort small keys in dictionary order, not whole galleries with page maps.
        // Indices never leave this immutable snapshot; ties keep the original order.
        var order = items.indices.map { index in
            let entry = items[index]
            let rank: Int
            switch entry.value.status {
            case .queued, .resolving, .downloading: rank = 0
            case .paused, .failed: rank = 1
            case .completed: rank = 2
            }
            let position = rank == 0 ? positions[entry.key] ?? -1 : -1
            return (index: index, rank: rank, position: position, date: entry.value.updatedDate)
        }
        order.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.rank == 0 ? lhs.position < rhs.position : lhs.date > rhs.date
        }
        return order.map { key in
            snapshot(items[key.index].value, options: options, connectivity: connectivity)
        }
    }

    private nonisolated static func snapshot(
        _ item: GalleryCacheItem, options: [String: CacheDownloadOptions], connectivity: DownloadConnectivity?
    ) -> GalleryCacheItem {
        guard let option = options[item.id] else { return item }
        var result = item
        result.waitingForNetwork = connectivity?.permits(option) == false
        return result
    }

    private func itemSnapshot(gid: String) -> GalleryCacheItem? {
        storedItems[gid].map { Self.snapshot($0, options: pendingOptions, connectivity: connectivity) }
    }

    private func publishItem(gid: String) {
        guard let subscribers = itemContinuations[gid] else { return }
        let item = itemSnapshot(gid: gid)
        subscribers.values.forEach { $0.yield(item) }
    }

    // Only narrow known one-book writes. Reconciliation, network changes and
    // bulk operations must wake every window even if the old metadata matches.
    private func publish(changedGID: String? = nil) {
        if !continuations.isEmpty {
            let items = sortedItems
            continuations.values.forEach { $0.yield(items) }
        }
        if let changedGID {
            publishItem(gid: changedGID)
        } else {
            for gid in itemContinuations.keys { publishItem(gid: gid) }
        }
        for (operationID, subscribers) in operationContinuations {
            guard operationOutcomes[operationID] == nil,
                  let gid = operationGIDsByID[operationID],
                  operationIDsByGID[gid] == operationID,
                  let item = storedItems[gid]
            else { continue }
            subscribers.values.forEach { $0.yield(.progress(item)) }
        }
    }

    private func finishOperation(_ operationID: UUID, success: Bool) {
        guard let gid = operationGIDsByID[operationID] else { return }
        let wasPrioritized = prioritizedOperationIDs.remove(operationID) != nil
        let shouldDiscardOutcome = discardedOutcomeOperationIDs.remove(operationID) != nil
        if let subscribers = operationContinuations.removeValue(forKey: operationID) {
            subscribers.values.forEach {
                $0.yield(.finished(success: success))
                $0.finish()
            }
        } else if wasPrioritized && !shouldDiscardOutcome {
            operationOutcomes[operationID] = success
        }
        operationGIDsByID.removeValue(forKey: operationID)
        if operationIDsByGID[gid] == operationID {
            operationIDsByGID.removeValue(forKey: gid)
        }
        performDeferredRefreshIfPossible()
    }

    private func performDeferredRefreshIfPossible() {
        guard needsRefresh,
              tasks.isEmpty,
              pendingGIDs.isEmpty,
              operationGIDsByID.isEmpty
        else { return }
        needsRefresh = false
        refresh()
    }

    private func loadItemsIfNeeded() {
        guard !didLoadItems else { return }
        didLoadItems = true
        guard let fileURL = FileUtil.galleryCacheLibraryIndexURL,
              let index = GalleryCacheLibraryIndexStore(
                fileURL: fileURL,
                maximumByteCount: Self.maximumLibraryIndexByteCount
              ).load()
        else { return }

        var isCanonical = index.schemaVersion == GalleryCacheLibraryIndex.currentSchemaVersion
        indexedDirectories = index.directories.reduce(into: [:]) { result, element in
            let (folderName, entry) = element
            guard Set(entry.item.pageFiles.values).count == entry.item.pageFiles.count,
                  let item = normalizedIndexedItem(entry.item, folderName: folderName)
            else { return }
            let needsRepair = item != entry.item || !item.remoteImageURLs.isEmpty || !item.originalImageURLs.isEmpty
            if needsRepair {
                isCanonical = false
            }
            // The index deliberately omits download sources. Reconcile these
            // summaries from the manifest before a resume can overwrite it.
            // Legacy timestamps are rounded and cannot establish a clean hit.
            if index.schemaVersion == 1 || needsRepair || item.status != .completed
                || item.pageFiles.count != item.pageCount || item.directoryIdentifier == nil
                || item.pageIdentifiers?.count != item.pageCount {
                deferredManualGIDs.insert(item.id)
            }
            result[folderName] = .init(
                fingerprint: entry.fingerprint,
                item: item
            )
        }
        if isCanonical && indexedDirectories.count == index.directories.count {
            persistedIndexFingerprint = GalleryCacheDirectoryFingerprint.fileFingerprint(at: fileURL)
        }
        rebuildStoredItems()
    }

    func repair(_ candidates: [LibraryRepair], options: CacheDownloadOptions) async {
        guard refresh(manual: true) else { return }
        let operations = candidates.compactMap { candidate -> GalleryCacheOperation? in
            guard let item = storedItems[candidate.id], !item.status.isActive,
                  item.directoryIdentifier == candidate.directory, item.canRepair,
                  managedDirectoriesByGID[item.id]?.count == 1,
                  let directory = try? verifiedDirectoryURL(gid: item.id) else { return nil }
            let files = reconciledPageFiles(item, in: directory)
            let missing = Set(1...item.pageCount).subtracting(files.keys)
            guard !missing.isEmpty, missing.isSubset(of: candidate.pages),
                  files == item.pageFiles else { return nil }
            return resume(gid: item.id, options: options)
        }
        await startUserInitiatedCacheOperations(operations)
    }

    private func reconcileLibraryIfNeeded() -> Bool {
        didReconcileLibrary || refresh()
    }

    @discardableResult
    private func reconcileLibrary(preserving busy: Set<String> = []) -> Bool {
        guard let rootURL = prepareRootDirectory(),
              let directoryURLs = try? FileManager.default.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [],
                options: [.skipsHiddenFiles]
              )
        else { return false }
        ensureDirectoryPresenter(for: rootURL)

        let previousDirectories = indexedDirectories
        var unchangedIndex = persistedIndexFingerprint != nil
        // A manual refresh can import other folders while a long download owns its files.
        var reconciledDirectories = previousDirectories.filter { busy.contains($0.value.item.id) }
        var reconciledManagedDirectories = managedDirectoriesByGID.filter { busy.contains($0.key) }
        let busyFolders = Set(reconciledDirectories.keys)
            .union(reconciledManagedDirectories.values.flatMap { $0.keys.map(\.lastPathComponent) })
            .union(busy.compactMap { storedItems[$0]?.folderName })

        for directoryURL in directoryURLs {
            let standardizedDirectoryURL = directoryURL.standardizedFileURL
            let folderName = standardizedDirectoryURL.lastPathComponent
            guard !busyFolders.contains(folderName),
                  let directory = GalleryCacheDirectoryFingerprint.captureDirectory(
                    at: standardizedDirectoryURL, includingIdentity: true
                  )
            else { continue }

            let item: GalleryCacheItem
            let fingerprint: GalleryCacheDirectoryFingerprint
            // A later progress write may have refreshed the fingerprint after an external edit.
            if let previousEntry = previousDirectories[folderName],
               !deferredManualGIDs.contains(previousEntry.item.id),
               previousEntry.fingerprint == directory.fingerprint,
               let indexedItem = normalizedIndexedItem(
                previousEntry.item,
                folderName: folderName
               )
            {
                item = indexedItem
                // Reuse performed no writes. Do not stamp an unscanned, concurrent Files
                // edit onto the old item; the next refresh must still see that change.
                fingerprint = directory.fingerprint
                if previousEntry.item.status.isActive { unchangedIndex = false }
            } else if let reconciledItem = reconciledItem(from: standardizedDirectoryURL),
                      let updated = GalleryCacheDirectoryFingerprint.capture(at: standardizedDirectoryURL) {
                // A paused book can regain its direct links without changing
                // anything that belongs in the redacted, on-disk index.
                if unchangedIndex {
                    let entry = GalleryCacheLibraryIndex.DirectoryEntry(fingerprint: updated, item: reconciledItem)
                    unchangedIndex = previousDirectories[folderName].map(entry.matchesStoredSummary) ?? false
                }
                item = reconciledItem
                fingerprint = updated
            } else {
                continue
            }

            guard !busy.contains(item.id), let directoryIdentifier = item.directoryIdentifier else { continue }
            reconciledDirectories[folderName] = .init(
                fingerprint: fingerprint,
                item: item
            )
            reconciledManagedDirectories[item.id, default: [:]][standardizedDirectoryURL] = .init(
                url: standardizedDirectoryURL,
                directoryIdentifier: directoryIdentifier,
                fileResourceIdentifier: directory.identifier,
                createdByCurrentManager: false
            )
        }

        indexedDirectories = reconciledDirectories
        managedDirectoriesByGID = reconciledManagedDirectories
        rebuildStoredItems(preserving: busy)
        didReconcileLibrary = true
        if !unchangedIndex || previousDirectories.count != reconciledDirectories.count {
            persistedIndexFingerprint = nil
        }
        // A clean in-memory index isn't enough: iOS can purge the on-disk cache.
        if let persistedIndexFingerprint, let url = FileUtil.galleryCacheLibraryIndexURL,
           GalleryCacheDirectoryFingerprint.fileFingerprint(at: url) == persistedIndexFingerprint {
            return true
        }
        writeLibraryIndexNow()
        return true
    }

    private static func changed(_ info: stat, after date: Date) -> Bool {
        let changed = info.st_ctimespec
        return Double(changed.tv_sec) + Double(changed.tv_nsec) / 1_000_000_000 > date.timeIntervalSince1970
    }

    private func reconciledItem(from directoryURL: URL) -> GalleryCacheItem? {
        let decodedItem: GalleryCacheItem
        let importedFromJHenTai: Bool
        if let item = decodedCacheItem(from: directoryURL) {
            decodedItem = item
            importedFromJHenTai = false
        } else if let item = JHenTaiCacheImporter.importItem(
            from: directoryURL,
            maximumMetadataByteCount: Self.maximumManifestByteCount
        ),
                  isValidMetadata(item)
        {
            decodedItem = item
            importedFromJHenTai = true
        } else {
            return nil
        }

        guard var item = normalizedIndexedItem(
            decodedItem,
            folderName: directoryURL.lastPathComponent
        ) else { return nil }
        if item.directoryIdentifier == nil {
            item.directoryIdentifier = UUID()
        }
        item.pageFiles = reconciledPageFiles(item, in: directoryURL)
        item.pageFailures = item.pageFailures?.filter {
            (1...item.pageCount).contains($0.key) && item.pageFiles[$0.key] == nil
        }
        var pageIdentifiers = item.pageIdentifiers?.filter {
            item.pageFiles[$0.key] == decodedItem.pageFiles[$0.key]
        } ?? [:]
        for index in item.pageFiles.keys where pageIdentifiers[index] == nil {
            pageIdentifiers[index] = UUID()
        }
        item.remoteImageURLs = item.remoteImageURLs.filter {
            item.pageFiles[$0.key] == nil
        }
        item.originalImageURLs = item.originalImageURLs.filter {
            item.pageFiles[$0.key] == nil
        }
        if let coverFileURL = item.coverFileURL {
            if !FileManager.default.fileExists(atPath: coverFileURL.path) {
                item.coverFileName = nil
            }
        } else {
            item.coverFileName = nil
        }
        if item.coverFileName == nil {
            item.coverFileName = item.pageFiles.min(by: { $0.key < $1.key })?.value
        }
        let previous = indexedDirectories[item.folderName]
        let previousDate = previous?.fingerprint.modificationDate
        let edits = editedPageIDs[item.id]
        let bytes = byteCount(of: item) { index, info in
            // Files can atomically replace a page while preserving its name,
            // size and mtime. Reuse the existing stat and compare change time.
            guard let previous, let pageID = pageIdentifiers[index],
                  previous.item.directoryIdentifier == item.directoryIdentifier,
                  previous.item.pageIdentifiers?[index] == pageID else { return }
            if edits?.contains(pageID) == true
                || previousDate.map({ Self.changed(info, after: $0) }) == true
                || previous.item.pageFiles[index] != item.pageFiles[index] {
                pageIdentifiers[index] = UUID()
            }
        }
        item.pageIdentifiers = pageIdentifiers
        item.byteCount = bytes
        if item.hasAllPages {
            item.status = .completed
            item.errorDescription = nil
            item.pageFailures = nil
            item.retryPage = nil
            item.remoteImageURLs.removeAll()
            item.originalImageURLs.removeAll()
        } else if item.status == .completed {
            item.status = .paused
            item.resumeOnLaunch = nil
        }

        removeStalePartialFiles(in: directoryURL)
        if importedFromJHenTai || item != decodedItem {
            try? writeManifest(item, to: directoryURL)
        }
        return item
    }

    private func normalizedIndexedItem(
        _ indexedItem: GalleryCacheItem,
        folderName: String
    ) -> GalleryCacheItem? {
        guard !folderName.isEmpty,
              URL(fileURLWithPath: folderName).lastPathComponent == folderName,
              isValidMetadata(indexedItem)
        else { return nil }

        var item = indexedItem
        item.folderName = folderName
        let pages = 1...item.pageCount
        if !item.remoteImageURLs.isEmpty {
            item.remoteImageURLs = item.remoteImageURLs.filter {
                pages.contains($0.key) && $0.value.isCacheRemoteURL
            }
        }
        if !item.originalImageURLs.isEmpty {
            item.originalImageURLs = item.originalImageURLs.filter {
                pages.contains($0.key) && $0.value.isCacheRemoteURL
            }
        }
        // Canonical page maps can retain the decoded dictionaries' storage.
        if !item.pageFiles.keys.allSatisfy(pages.contains) {
            item.pageFiles = item.pageFiles.filter { pages.contains($0.key) }
        }
        if let identifiers = item.pageIdentifiers, identifiers.keys.contains(where: { item.pageFiles[$0] == nil }) {
            item.pageIdentifiers = identifiers.filter { item.pageFiles[$0.key] != nil }
        }
        if item.status.isActive {
            item.status = .paused
            item.resumeOnLaunch = true
        }
        return item
    }

    private func rebuildStoredItems(preserving busy: Set<String> = []) {
        storedItems = storedItems.filter { busy.contains($0.key) }
        localImageURLsByGID = localImageURLsByGID.filter { busy.contains($0.key) }
        for entry in indexedDirectories.values where !busy.contains(entry.item.id) {
            let item = entry.item
            let shouldUseItem: Bool
            if let existing = storedItems[item.id] {
                shouldUseItem = item.cachedPageCount > existing.cachedPageCount
                    || (
                        item.cachedPageCount == existing.cachedPageCount
                            && item.updatedDate > existing.updatedDate
                    )
            } else {
                shouldUseItem = true
            }
            if shouldUseItem {
                storedItems[item.id] = item
            }
        }
    }

    nonisolated func decodedCacheItem(from directoryURL: URL) -> GalleryCacheItem? {
        let manifestURL = directoryURL.appendingPathComponent(
            GalleryCacheItem.manifestFileName
        )
        guard let manifestValues = try? manifestURL.resourceValues(
            forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        ),
              manifestValues.isRegularFile == true,
              manifestValues.isSymbolicLink != true,
              let manifestSize = manifestValues.fileSize,
              manifestSize > 0,
              manifestSize <= Self.maximumManifestByteCount,
              let data = try? Data(contentsOf: manifestURL, options: .mappedIfSafe)
        else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let item = try? decoder.decode(GalleryCacheItem.self, from: data),
              isValidMetadata(item)
        else { return nil }
        return item
    }

    @discardableResult
    private func prepareRootDirectory() -> URL? {
        guard var rootURL = FileUtil.prepareGalleryCachesDirectoryURL() else { return nil }
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? rootURL.setResourceValues(resourceValues)
        return rootURL
    }

    private func ensureDirectoryPresenter(for rootURL: URL) {
        guard directoryPresenter?.presentedItemURL != rootURL else { return }
        if let directoryPresenter {
            NSFileCoordinator.removeFilePresenter(directoryPresenter)
        }
        let presenter = GalleryCacheDirectoryPresenter(url: rootURL) {
            Task {
                await GalleryCacheManager.shared.scheduleDirectoryRefresh()
            }
        }
        directoryPresenter = presenter
        NSFileCoordinator.addFilePresenter(presenter)
    }

    private func scheduleDirectoryRefresh() {
        directoryRefreshTask?.cancel()
        directoryRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.performScheduledDirectoryRefresh()
        }
    }

    private func performScheduledDirectoryRefresh() {
        directoryRefreshTask = nil
        // A download may defer the full scan. Readers must still revalidate
        // directory identity now, including unrelated books replaced in Files.
        if !refresh() {
            for gid in itemContinuations.keys { publishItem(gid: gid) }
        }
    }

    private func updateLibraryIndex(
        item: GalleryCacheItem,
        directoryURL: URL
    ) {
        guard let fingerprint = GalleryCacheDirectoryFingerprint.capture(
            at: directoryURL
        ) else { return }
        indexedDirectories[directoryURL.lastPathComponent] = .init(
            fingerprint: fingerprint,
            item: item
        )
        scheduleLibraryIndexWrite()
    }

    private func removeIndexedDirectories(gid: String) {
        indexedDirectories = indexedDirectories.filter { $0.value.item.id != gid }
        scheduleLibraryIndexWrite()
    }

    private func scheduleLibraryIndexWrite() {
        persistedIndexFingerprint = nil
        libraryIndexWriteTask?.cancel()
        libraryIndexWriteTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.performScheduledLibraryIndexWrite()
        }
    }

    private func performScheduledLibraryIndexWrite() {
        guard !Task.isCancelled else { return }
        libraryIndexWriteTask = nil
        writeLibraryIndexNow()
    }

    private func writeLibraryIndexNow() {
        libraryIndexWriteTask?.cancel()
        libraryIndexWriteTask = nil
        persistedIndexFingerprint = nil
        guard let fileURL = FileUtil.galleryCacheLibraryIndexURL else { return }
        let persistedDirectories = indexedDirectories.mapValues(\.persisted)
        do {
            try GalleryCacheLibraryIndexStore(
                fileURL: fileURL,
                maximumByteCount: Self.maximumLibraryIndexByteCount
            ).save(.init(directories: persistedDirectories))
            persistedIndexFingerprint = GalleryCacheDirectoryFingerprint.fileFingerprint(at: fileURL)
        } catch {
            Logger.error("Unable to persist cache library index: \(error)")
        }
    }

    @discardableResult
    private func persist(gid: String) -> Error? {
        do {
            guard prepareRootDirectory() != nil,
                  let item = storedItems[gid],
                  isValidMetadata(item)
            else { throw GalleryCacheManagerError.invalidMetadata }
            let directoryURL = try writableDirectoryURL(gid: gid, item: item)
            try writeManifest(item, to: directoryURL)
            updateLibraryIndex(item: item, directoryURL: directoryURL)
            return nil
        } catch {
            return error
        }
    }

    nonisolated static func manifestData(_ item: GalleryCacheItem) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // A checkpoint is rewritten for every page. Keep the same size limit
        // and indentation, but order keys only on infrequent state changes.
        encoder.outputFormatting = item.status == .downloading ? [.prettyPrinted] : [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(item)
        guard data.count <= Self.maximumManifestByteCount else {
            throw GalleryCacheManagerError.invalidMetadata
        }
        return data
    }

    private func writeManifest(_ item: GalleryCacheItem, to directoryURL: URL) throws {
        try Self.manifestData(item).write(
            to: directoryURL.appendingPathComponent(GalleryCacheItem.manifestFileName),
            options: .atomic
        )
    }

    private func recordPersistenceFailure(_ error: Error, gid: String) {
        guard var item = storedItems[gid] else { return }
        item.status = .failed
        item.errorDescription = Self.errorDescription(error)
        item.updatedDate = .now
        storedItems[gid] = item
    }

    private func prepareOperation(
        gid: String,
        options: CacheDownloadOptions,
        page: Int? = nil,
        publishChange: Bool = true
    ) -> GalleryCacheOperation? {
        guard var item = storedItems[gid],
              isValidMetadata(item),
              !item.isComplete
        else { return nil }
        if item.status.isActive,
           let operationID = operationIDsByGID[gid],
           operationGIDsByID[operationID] == gid
        {
            return .init(gid: gid, id: operationID, options: options)
        }

        let operationID = UUID()
        operationIDsByGID[gid] = operationID
        operationGIDsByID[operationID] = gid
        item.status = .queued
        item.retryPage = page
        item.resumeOnLaunch = true
        item.errorDescription = nil
        item.updatedDate = .now
        storedItems[gid] = item
        if let error = persist(gid: gid) {
            recordPersistenceFailure(error, gid: gid)
            if publishChange { publish(changedGID: gid) }
            finishOperation(operationID, success: false)
            return nil
        }
        if publishChange { publish(changedGID: gid) }
        return .init(gid: gid, id: operationID, options: options)
    }

    func activate(_ operations: [GalleryCacheOperation]) {
        loadItemsIfNeeded()
        var changed = false
        for operation in operations where queue(operation) { changed = true }
        guard changed else { return }
        publish()
        scheduleNext()
    }

    // New entries and changes to a waiting book's access policy both require a scheduling pass.
    @discardableResult
    private func queue(_ operation: GalleryCacheOperation) -> Bool {
        guard operationIDsByGID[operation.gid] == operation.id,
              operationGIDsByID[operation.id] == operation.gid,
              let item = storedItems[operation.gid],
              isValidMetadata(item),
              !item.isComplete
        else { return false }
        if let cacheTask = tasks[operation.gid],
           cacheTask.operationID == operation.id,
           !retiringGIDs.contains(operation.gid)
        {
            return false
        }
        let options = currentAccess(for: operation.options)
        if let previous = pendingOptions[operation.gid] {
            guard previous != options else { return false }
            pendingOptions[operation.gid] = options
            return true
        }
        guard item.status == .queued else { return false }

        pendingGIDs.append(operation.gid)
        pendingOptions[operation.gid] = options
        return true
    }

    private func currentAccess(for options: CacheDownloadOptions) -> CacheDownloadOptions {
        options.replacingAccess(cellularAllowed ?? options.allowsCellularAccess)
    }

    func activatePrioritized(
        _ operations: [GalleryCacheOperation],
        appending: Bool
    ) {
        loadItemsIfNeeded()
        var prioritizedGIDs = [String]()
        var seenOperationIDs = Set<UUID>()
        var didAcceptOperation = false

        for operation in operations {
            guard seenOperationIDs.insert(operation.id).inserted,
                  operationIDsByGID[operation.gid] == operation.id,
                  operationGIDsByID[operation.id] == operation.gid,
                  let item = storedItems[operation.gid],
                  isValidMetadata(item),
                  !item.isComplete
            else { continue }

            if let cacheTask = tasks[operation.gid],
               cacheTask.operationID == operation.id,
               !retiringGIDs.contains(operation.gid)
            {
                prioritizedOperationIDs.insert(operation.id)
                didAcceptOperation = true
                continue
            }
            guard item.status == .queued
                    || pendingOptions[operation.gid] != nil
            else { continue }

            prioritizedOperationIDs.insert(operation.id)
            didAcceptOperation = true
            pendingOptions[operation.gid] = currentAccess(for: operation.options)
            prioritizedGIDs.append(operation.gid)
        }
        guard didAcceptOperation else { return }

        let prioritizedGIDSet = Set(prioritizedGIDs)
        let remainingGIDs = pendingGIDs.filter { !prioritizedGIDSet.contains($0) }
        let existingPrioritizedGIDs = remainingGIDs.filter { gid in
            operationIDsByGID[gid].map(prioritizedOperationIDs.contains) == true
        }
        let ordinaryGIDs = remainingGIDs.filter { gid in
            operationIDsByGID[gid].map(prioritizedOperationIDs.contains) != true
        }
        pendingGIDs = appending
            ? existingPrioritizedGIDs + prioritizedGIDs + ordinaryGIDs
            : prioritizedGIDs + existingPrioritizedGIDs + ordinaryGIDs

        if let (gid, cacheTask) = tasks.first,
           !prioritizedOperationIDs.contains(cacheTask.operationID),
           !retiringGIDs.contains(gid),
           !preemptingGIDs.contains(gid),
           operationIDsByGID[gid] == cacheTask.operationID
        {
            preemptingGIDs.insert(gid)
            pendingGIDs.removeAll { $0 == gid }
            let priorityCount = pendingGIDs.prefix { pendingGID in
                operationIDsByGID[pendingGID].map(prioritizedOperationIDs.contains) == true
            }.count
            pendingGIDs.insert(gid, at: priorityCount)
            pendingOptions[gid] = cacheTask.options
            cacheTask.task.cancel()
        }
        publish()
        scheduleNext()
    }

    private func scheduleNext() {
        guard tasks.isEmpty else { return }
        if pendingGIDs.isEmpty {
            monitor?.cancel()
            monitor = nil
            connectivity = nil
            return
        }
        if monitor == nil {
            let watcher = NWPathMonitor()
            monitor = watcher
            watcher.pathUpdateHandler = { [weak self, weak watcher] path in
                let status = DownloadConnectivity(online: path.status == .satisfied,
                                                  cellular: path.usesInterfaceType(.cellular))
                Task { [weak self, weak watcher] in
                    guard let watcher else { return }
                    await self?.updateConnectivity(status, source: watcher)
                }
            }
            watcher.start(queue: DispatchQueue(label: "dev.ehpanda.download-path"))
            return
        }
        guard let connectivity else { return }
        while let position = pendingGIDs.firstIndex(where: {
            guard let options = pendingOptions[$0] else { return true }
            return connectivity.permits(options)
        }) {
            let gid = pendingGIDs.remove(at: position)
            guard let options = pendingOptions.removeValue(forKey: gid) else { continue }
            guard let operationID = operationIDsByGID[gid],
                  let item = storedItems[gid],
                  isValidMetadata(item),
                  !item.isComplete
            else {
                if let operationID = operationIDsByGID[gid] {
                    finishOperation(operationID, success: false)
                }
                continue
            }

            launch(gid: gid, operationID: operationID, options: options)
            return
        }
    }

    private func launch(
        gid: String,
        operationID: UUID,
        options: CacheDownloadOptions
    ) {
        let generation = UUID()
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runDownload(
                gid: gid,
                operationID: operationID,
                generation: generation,
                options: options
            )
        }
        tasks[gid] = .init(
            generation: generation,
            operationID: operationID,
            options: options,
            task: task
        )
    }

    private func runDownload(
        gid: String,
        operationID: UUID,
        generation: UUID,
        options: CacheDownloadOptions
    ) async {
        let requestedPage = storedItems[gid]?.retryPage
        do {
            try await performDownload(gid: gid, options: options)
        } catch {
            if tasks[gid]?.generation == generation,
               operationIDsByGID[gid] == operationID,
               !retiringGIDs.contains(gid),
               var item = storedItems[gid]
            {
                if !Task.isCancelled, let failure = error as? URLError,
                   [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(failure.code),
                   let path = monitor?.currentPath,
                   let running = tasks[gid] {
                    let latest = DownloadConnectivity(online: path.status == .satisfied,
                                                      cellular: path.usesInterfaceType(.cellular))
                    if !latest.permits(running.options) { updateConnectivity(latest) }
                }
                if preemptingGIDs.contains(gid) {
                    item.status = .queued
                    item.errorDescription = nil
                } else if Task.isCancelled {
                    if item.status.isActive {
                        item.status = .paused
                    }
                } else {
                    Self.recordDownloadFailure(error, in: &item)
                }
                item.updatedDate = .now
                storedItems[gid] = item
                persist(gid: gid)
                publish()
            }
        }
        if tasks[gid]?.generation == generation {
            let partialSuccess = requestedPage.map { page in
                storedItems[gid]?.pageFiles[page] != nil && storedItems[gid]?.status == .paused
            } ?? false
            let succeeded = operationIDsByGID[gid] == operationID
                && (storedItems[gid]?.isComplete == true || partialSuccess)
            let wasPreempted = preemptingGIDs.remove(gid) != nil
            tasks.removeValue(forKey: gid)
            retiringGIDs.remove(gid)
            if succeeded || !wasPreempted {
                if succeeded {
                    removePending(gid: gid)
                }
                finishOperation(operationID, success: succeeded)
            }
            scheduleNext()
        }
    }

    private func performDownload(gid: String, options: CacheDownloadOptions) async throws {
        try Task.checkCancellation()
        try setStatus(.resolving, gid: gid)

        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = options.allowsCellularAccess
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if options.bypassesSNIFiltering {
            configuration.protocolClasses = [DFURLProtocol.self]
                + (configuration.protocolClasses ?? [])
        }
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        if storedItems[gid]?.retryPage == nil { try await cacheCoverIfNeeded(gid: gid, session: session) }
        try Task.checkCancellation()
        try setStatus(.downloading, gid: gid)
        try await downloadPages(gid: gid, options: options, session: session)
        try Task.checkCancellation()

        guard var item = storedItems[gid] else { throw AppError.notFound }
        if item.hasAllPages {
            item.status = .completed
            item.resumeOnLaunch = nil
            item.errorDescription = nil
            item.pageFailures = nil
            item.remoteImageURLs.removeAll()
            item.originalImageURLs.removeAll()
        } else if let page = item.retryPage, item.pageFiles[page] != nil {
            item.status = .paused
            item.resumeOnLaunch = false
        } else {
            throw AppError.notFound
        }
        item.retryPage = nil
        item.updatedDate = .now
        storedItems[gid] = item
        if let error = persist(gid: gid) {
            throw error
        }
        publish()
    }

    private func setStatus(_ status: GalleryCacheStatus, gid: String) throws {
        guard var item = storedItems[gid] else {
            throw GalleryCacheManagerError.invalidMetadata
        }
        item.status = status
        item.updatedDate = .now
        storedItems[gid] = item
        if let error = persist(gid: gid) {
            throw error
        }
        publish(changedGID: gid)
    }

    private func cacheCoverIfNeeded(gid: String, session: URLSession) async throws {
        guard let item = storedItems[gid],
              item.coverFileName == nil,
              let coverURL = item.detail.coverURL ?? item.gallery.coverURL
        else { return }

        do {
            let download = try await GalleryPageDownloader.downloadFile(index: 0, url: coverURL, session: session)
            try Task.checkCancellation()
            guard var updatedItem = storedItems[gid] else {
                throw GalleryCacheManagerError.invalidMetadata
            }
            let directoryURL = try verifiedDirectoryURL(gid: gid)
            let fileName = "cover.\(fileExtension(for: download))"
            try storeDownloadedFile(
                download.temporaryFileURL,
                at: directoryURL.appendingPathComponent(fileName)
            )
            updatedItem.coverFileName = fileName
            updatedItem.byteCount += download.byteCount
            updatedItem.updatedDate = .now
            storedItems[gid] = updatedItem
            if let error = persist(gid: gid) {
                throw error
            }
            publish(changedGID: gid)
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
        }
    }

    private func downloadPages(
        gid: String,
        options: CacheDownloadOptions,
        session: URLSession
    ) async throws {
        let downloader = GalleryPageDownloader(session: session, concurrency: options.concurrentDownloads)
        // A reader can invalidate a corrupt local file while a download is in progress.
        for _ in 0...3 {
            try Task.checkCancellation()
            guard let item = storedItems[gid] else { throw GalleryCacheManagerError.invalidMetadata }
            if item.hasAllPages { return }
            if let page = item.retryPage, item.pageFiles[page] != nil { return }
            try await downloader.downloadMissingPages(of: item) { page in
                try self.write(download: page, gid: gid)
            }
        }
    }

    private func write(download: DownloadedCachePage, gid: String) throws {
        try Task.checkCancellation()
        guard var item = storedItems[gid] else {
            throw GalleryCacheManagerError.invalidMetadata
        }
        let directoryURL = try verifiedDirectoryURL(gid: gid)
        let destinationURL = try GalleryPageFile.destination(
            in: directoryURL, item: item, index: download.index, extension: fileExtension(for: download)
        )
        try storeDownloadedFile(
            download.temporaryFileURL,
            at: destinationURL
        )
        item.pageFiles[download.index] = destinationURL.lastPathComponent
        item.pageFailures?.removeValue(forKey: download.index)
        var pageIdentifiers = item.pageIdentifiers ?? [:]
        pageIdentifiers[download.index] = UUID()
        item.pageIdentifiers = pageIdentifiers
        item.remoteImageURLs.removeValue(forKey: download.index)
        item.originalImageURLs.removeValue(forKey: download.index)
        item.byteCount += download.byteCount
        item.updatedDate = .now
        storedItems[gid] = item
        localImageURLsByGID[gid]?[download.index] = destinationURL
        if let error = persist(gid: gid) {
            throw error
        }
        publish(changedGID: gid)
    }

    private func fileExtension(for download: DownloadedCachePage) -> String {
        if let mimeType = download.response.mimeType?.lowercased() {
            switch mimeType {
            case "image/jpeg":
                return "jpg"
            case "image/png":
                return "png"
            case "image/gif":
                return "gif"
            case "image/webp":
                return "webp"
            case "image/avif":
                return "avif"
            default:
                break
            }
        }

        let pathExtension = download.sourceURL.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "gif", "webp", "avif"].contains(pathExtension) {
            return pathExtension == "jpeg" ? "jpg" : pathExtension
        }
        switch download.typeIdentifier?.lowercased() {
        case "public.jpeg", "public.jpg":
            return "jpg"
        case "public.png":
            return "png"
        case "com.compuserve.gif":
            return "gif"
        case "org.webmproject.webp":
            return "webp"
        case "public.avif":
            return "avif"
        default:
            break
        }
        return "jpg"
    }

    private func availableFolderName(gid: String, title: String) -> String {
        let baseName = folderName(gid: gid, title: title)
        guard let rootURL = prepareRootDirectory() else { return baseName }
        var candidate = baseName
        var suffix = 2
        while FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent(candidate, isDirectory: true).path
        ) {
            candidate = "\(baseName) (\(suffix))"
            suffix += 1
            if suffix > 10_000 {
                return "\(gid) - \(UUID().uuidString)"
            }
        }
        return candidate
    }

    private func folderName(gid: String, title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
            .union(.controlCharacters)
        let sanitized = title
            .components(separatedBy: forbidden)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = sanitized.prefixUTF8Bytes(180)
        let suffix = truncated.isEmpty ? "Gallery" : truncated
        return "\(gid) - \(suffix)"
    }

    private func writableDirectoryURL(
        gid: String,
        item: GalleryCacheItem
    ) throws -> URL {
        guard let directoryURL = item.directoryURL?.standardizedFileURL,
              let directoryIdentifier = item.directoryIdentifier
        else { throw GalleryCacheManagerError.invalidMetadata }

        if let managedDirectory = managedDirectoriesByGID[gid]?[directoryURL] {
            guard isCurrentManagedDirectory(managedDirectory, gid: gid) else {
                throw CocoaError(.fileWriteFileExists)
            }
            return directoryURL
        }

        var isDirectory: ObjCBool = false
        guard !FileManager.default.fileExists(
            atPath: directoryURL.path,
            isDirectory: &isDirectory
        ) else {
            throw CocoaError(.fileWriteFileExists)
        }

        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: false
        )
        let managedDirectory = try captureManagedDirectory(
            at: directoryURL,
            directoryIdentifier: directoryIdentifier
        )
        managedDirectoriesByGID[gid, default: [:]][directoryURL] = managedDirectory
        return directoryURL
    }

    private func verifiedDirectoryURL(gid: String) throws -> URL {
        // Use the directory captured at reconciliation, not a second lookup of
        // Documents/Downloads. isCurrentManagedDirectory validates the live path.
        guard let item = storedItems[gid],
              let managedDirectory = managedDirectoriesByGID[gid]?.values.first(where: {
                $0.directoryIdentifier == item.directoryIdentifier && $0.url.lastPathComponent == item.folderName
              }),
              isCurrentManagedDirectory(managedDirectory, gid: gid)
        else { throw CocoaError(.fileNoSuchFile) }
        return managedDirectory.url
    }

    private func captureManagedDirectory(
        at directoryURL: URL,
        directoryIdentifier: UUID
    ) throws -> ManagedCacheDirectory {
        let values = try directoryURL.resourceValues(
            forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .fileResourceIdentifierKey
            ]
        )
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw GalleryCacheManagerError.invalidMetadata
        }
        return .init(
            url: directoryURL.standardizedFileURL,
            directoryIdentifier: directoryIdentifier,
            fileResourceIdentifier: values.fileResourceIdentifier as? AnyHashable,
            createdByCurrentManager: true
        )
    }

    private func isCurrentManagedDirectory(
        _ managedDirectory: ManagedCacheDirectory,
        gid: String
    ) -> Bool {
        guard directoryResourceMatches(managedDirectory) else { return false }
        if managedDirectory.fileResourceIdentifier != nil {
            return true
        }
        return manifestMatches(managedDirectory, gid: gid)
    }

    private func directoryResourceMatches(
        _ managedDirectory: ManagedCacheDirectory
    ) -> Bool {
        var directory = managedDirectory.url
        directory.removeAllCachedResourceValues()
        guard let rootURL = FileUtil.galleryCachesDirectoryURL?.standardizedFileURL,
              directory.deletingLastPathComponent() == rootURL,
              let values = try? directory.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .fileResourceIdentifierKey
                ]
              ),
              values.isDirectory == true,
              values.isSymbolicLink != true
        else { return false }

        if let expectedIdentifier = managedDirectory.fileResourceIdentifier {
            return values.fileResourceIdentifier as? AnyHashable == expectedIdentifier
        }
        return true
    }

    private func manifestMatches(
        _ managedDirectory: ManagedCacheDirectory,
        gid: String
    ) -> Bool {
        let manifestURL = managedDirectory.url.appendingPathComponent(
            GalleryCacheItem.manifestFileName
        )
        guard let values = try? manifestURL.resourceValues(
            forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        ),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize,
              fileSize > 0,
              fileSize <= Self.maximumManifestByteCount,
              let data = try? Data(contentsOf: manifestURL, options: .mappedIfSafe)
        else { return false }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let item = try? decoder.decode(GalleryCacheItem.self, from: data) else {
            return false
        }
        return item.id == gid
            && item.directoryIdentifier == managedDirectory.directoryIdentifier
            && isValidMetadata(item)
    }

    private func removeStalePartialFiles(in directoryURL: URL) {
        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return }

        for fileURL in fileURLs {
            guard isInternalPartialFile(fileURL) else { continue }
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func isInternalPartialFile(_ fileURL: URL) -> Bool {
        let components = fileURL.lastPathComponent.split(
            separator: ".",
            omittingEmptySubsequences: false
        )
        guard components.count >= 4,
              components.last == "partial",
              UUID(uuidString: String(components[components.count - 2])) != nil,
              let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
              ),
              values.isRegularFile == true,
              values.isSymbolicLink != true
        else { return false }
        return true
    }

    private nonisolated func isValidMetadata(_ item: GalleryCacheItem) -> Bool {
        isValidGalleryID(item.id)
            && item.detail.gid == item.id
            && GalleryCacheItem.isValidPageCount(item.pageCount)
            && item.gallery.pageCount == item.pageCount
            && (item.detail.pageCount == 0 || item.detail.pageCount == item.pageCount)
            && item.pageFiles.count <= GalleryCacheItem.maximumPageCount
            && (item.pageIdentifiers?.count ?? 0) <= GalleryCacheItem.maximumPageCount
            && item.remoteImageURLs.count <= GalleryCacheItem.maximumPageCount
            && item.originalImageURLs.count <= GalleryCacheItem.maximumPageCount
    }

    private nonisolated func isValidGalleryID(_ gid: String) -> Bool {
        guard gid.isValidGID, let value = Int(gid) else { return false }
        return value > 0
    }

    private func removePending(gid: String) {
        pendingOptions.removeValue(forKey: gid)
        pendingGIDs.removeAll { $0 == gid }
    }

    private func removeManagedDirectories(
        _ managedDirectories: [ManagedCacheDirectory],
        gid: String
    ) -> Bool {
        var targets = [URL: ManagedCacheDirectory]()
        for managedDirectory in managedDirectories {
            switch resolvedManagedDirectory(managedDirectory, gid: gid) {
            case .target(let target):
                targets[target.url] = target
            case .gone:
                continue
            case .conflict:
                return false
            }
        }
        guard targets.values.allSatisfy({ canRemoveManagedDirectory($0, gid: gid) }) else {
            return false
        }
        for target in targets.values {
            guard removeManagedDirectory(target, gid: gid) else {
                return false
            }
        }
        return true
    }

    private func removeManagedDirectory(
        _ managedDirectory: ManagedCacheDirectory,
        gid: String
    ) -> Bool {
        var coordinationError: NSError?
        var didRemove = false
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            writingItemAt: managedDirectory.url,
            options: .forDeleting,
            error: &coordinationError
        ) { coordinatedURL in
            let coordinatedDirectory = ManagedCacheDirectory(
                url: coordinatedURL.standardizedFileURL,
                directoryIdentifier: managedDirectory.directoryIdentifier,
                fileResourceIdentifier: managedDirectory.fileResourceIdentifier,
                createdByCurrentManager: managedDirectory.createdByCurrentManager
            )
            guard canRemoveManagedDirectory(coordinatedDirectory, gid: gid) else { return }
            do {
                try FileManager.default.removeItem(at: coordinatedDirectory.url)
                didRemove = true
            } catch {
                didRemove = false
            }
        }
        return coordinationError == nil && didRemove
    }

    private func resolvedManagedDirectory(
        _ managedDirectory: ManagedCacheDirectory,
        gid: String
    ) -> ManagedCacheDirectoryResolution {
        if canRemoveManagedDirectory(managedDirectory, gid: gid) {
            return .target(managedDirectory)
        }
        var foundConflict = directoryResourceMatches(managedDirectory)
        guard let rootURL = FileUtil.galleryCachesDirectoryURL,
              let directoryURLs = try? FileManager.default.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .fileResourceIdentifierKey
                ],
                options: [.skipsHiddenFiles]
              )
        else { return foundConflict ? .conflict : .gone }

        for directoryURL in directoryURLs {
            guard let values = try? directoryURL.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .fileResourceIdentifierKey
                ]
            ),
                  values.isDirectory == true,
                  values.isSymbolicLink != true
            else { continue }

            let resourceIdentifier = values.fileResourceIdentifier as? AnyHashable
            if let expectedIdentifier = managedDirectory.fileResourceIdentifier,
               resourceIdentifier != expectedIdentifier
            {
                continue
            }
            let candidate = ManagedCacheDirectory(
                url: directoryURL.standardizedFileURL,
                directoryIdentifier: managedDirectory.directoryIdentifier,
                fileResourceIdentifier: resourceIdentifier,
                createdByCurrentManager: managedDirectory.createdByCurrentManager
            )
            if manifestMatches(candidate, gid: gid) {
                return .target(candidate)
            }
            if managedDirectory.fileResourceIdentifier != nil
                || candidate.url == managedDirectory.url
            {
                foundConflict = true
            }
        }
        return foundConflict ? .conflict : .gone
    }

    private func canRemoveManagedDirectory(
        _ managedDirectory: ManagedCacheDirectory,
        gid: String
    ) -> Bool {
        guard directoryResourceMatches(managedDirectory) else { return false }
        if manifestMatches(managedDirectory, gid: gid) {
            return true
        }
        return managedDirectory.createdByCurrentManager
            && managedDirectory.fileResourceIdentifier != nil
            && isDisposableUnmanifestedDirectory(managedDirectory.url)
    }

    private func isDisposableUnmanifestedDirectory(_ directoryURL: URL) -> Bool {
        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return false }
        return fileURLs.allSatisfy(isInternalPartialFile)
    }

    private nonisolated func validatedPageFiles(_ item: GalleryCacheItem, in directory: URL) -> [Int: String] {
        guard GalleryCacheItem.isValidPageCount(item.pageCount) else { return [:] }
        var validated = [Int: String]()
        var firstPage = [String: Int](minimumCapacity: item.pageFiles.count)
        item.forEachLocalPage(in: directory) { index, name, _ in
            if let earlier = firstPage[name], earlier < index { return }
            if let previous = firstPage.updateValue(index, forKey: name) {
                validated[previous] = nil
            }
            validated[index] = name
        }
        return validated
    }

    nonisolated func reconciledPageFiles(
        _ item: GalleryCacheItem,
        in directoryURL: URL
    ) -> [Int: String] {
        var pageFiles = validatedPageFiles(item, in: directoryURL)
        // Only validated, distinct manifest files count. Discovery can only fill holes.
        if pageFiles.count == item.pageCount { return pageFiles }
        var seenFileNames = Set(pageFiles.values)
        let hasJHenTaiMetadata = FileManager.default.fileExists(
            atPath: directoryURL.appendingPathComponent(
                JHenTaiCacheImporter.metadataFileName
            ).path
        )

        let candidates = GalleryPageFile.numberedFiles(
            in: directoryURL,
            pageCount: item.pageCount,
            zeroBased: hasJHenTaiMetadata
        ) { index, name in
            // JHenTai picks its winner before checking for conflicts with the manifest.
            pageFiles[index] == nil && (hasJHenTaiMetadata || !seenFileNames.contains(name))
        }
        for (index, fileName) in candidates where seenFileNames.insert(fileName).inserted {
            pageFiles[index] = fileName
        }
        return pageFiles
    }

    private func byteCount(of item: GalleryCacheItem, inspect: (Int, stat) -> Void = { _, _ in }) -> Int64 {
        guard let directory = item.directoryURL else { return 0 }
        var seen = Set<String>()
        var count: Int64 = 0
        item.forEachLocalPage(in: directory) { index, name, info in
            if seen.insert(name).inserted { count += info.st_size }
            inspect(index, info)
        }
        if let name = item.coverFileName, !seen.contains(name), let cover = item.coverFileURL {
            count += Int64((try? cover.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return count
    }

    private nonisolated func storeDownloadedFile(
        _ temporaryFileURL: URL,
        at destinationURL: URL
    ) throws {
        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: temporaryFileURL) }
        let stagingURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).partial")
        do {
            try fileManager.moveItem(at: temporaryFileURL, to: stagingURL)
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            throw error
        }
    }

    private func optionsForExistingItem(
        _ item: GalleryCacheItem,
        fallback: CacheDownloadOptions
    ) -> CacheDownloadOptions {
        .init(
            imageQuality: item.imageQuality,
            concurrentDownloads: fallback.concurrentDownloads,
            allowsCellularAccess: fallback.allowsCellularAccess,
            bypassesSNIFiltering: fallback.bypassesSNIFiltering
        )
    }

    static func recordDownloadFailure(_ error: Error, in item: inout GalleryCacheItem) {
        var failures = item.pageFailures ?? [:]
        if let pages = error as? GalleryPageFailures {
            let canRefresh = item.canRefreshPageLinks
            for (page, cause) in pages.reasons {
                failures[page] = errorDescription(cause)
                if canRefresh {
                    item.remoteImageURLs.removeValue(forKey: page)
                    item.originalImageURLs.removeValue(forKey: page)
                }
            }
        } else if let page = item.retryPage {
            failures[page] = errorDescription(error)
        }
        item.pageFailures = failures.isEmpty ? nil : failures
        item.retryPage = nil
        item.status = .failed
        item.errorDescription = errorDescription(error)
    }

    private static func errorDescription(_ error: Error) -> String {
        switch error {
        case let pages as GalleryPageFailures:
            if let page = pages.rejectedPage, let cause = pages.reasons[page] {
                return "#\(page) · \(errorDescription(cause))"
            }
            guard let first = pages.reasons.min(by: { $0.key < $1.key }) else { return error.localizedDescription }
            return "#\(first.key) · \(errorDescription(first.value))"
        case let GalleryCacheManagerError.requestRejected(status):
            return "HTTP \(status)"
        case let appError as AppError:
            return appError.localizedDescription
        default:
            return error.localizedDescription
        }
    }
}

struct GalleryCacheActivityUnitProgress: Equatable {
    let completedUnitCount: Int64
    let totalUnitCount: Int64

    init(cachedPageCount: Int, totalPageCount: Int) {
        totalUnitCount = Int64(max(totalPageCount, 0))
        completedUnitCount = min(
            totalUnitCount,
            Int64(max(cachedPageCount, 0))
        )
    }
}

private actor GalleryCacheBackgroundTaskCoordinator {
    static let shared = GalleryCacheBackgroundTaskCoordinator()

    private struct ActivityProgress: Equatable {
        let title: String
        let status: GalleryCacheStatus
        let completedPageCount: Int
        let totalPageCount: Int
        let completedUnitCount: Int64
        let totalUnitCount: Int64

        init(item: GalleryCacheItem) {
            title = item.displayTitle
            status = item.status
            completedPageCount = item.cachedPageCount
            totalPageCount = item.pageCount
            let unitProgress = GalleryCacheActivityUnitProgress(
                cachedPageCount: completedPageCount,
                totalPageCount: totalPageCount
            )
            completedUnitCount = unitProgress.completedUnitCount
            totalUnitCount = unitProgress.totalUnitCount
        }

        var subtitle: String {
            [
                status.value,
                L10n.Localizable.CacheView.Value.pages(
                    completedPageCount,
                    totalPageCount
                )
            ].joined(separator: " - ")
        }
    }

    private struct Ticket {
        let identifier: String
        var pendingOperations: [GalleryCacheOperation]
        var currentOperation: GalleryCacheOperation?
        var itemsByOperationID: [UUID: GalleryCacheItem]
        var isRunning = false
        var isExpired = false
        var hadFailure = false
        var reportedCompletedUnitCount: Int64 = 0
        var lastDisplayedProgress: ActivityProgress?
        var lastReportedTotalUnitCount: Int64 = 0
    }

    private var registeredIdentifiers = Set<String>()
    private var ticketsByIdentifier = [String: Ticket]()
    private var expirationCleanupTasks = [String: Task<Void, Never>]()
    private var cancelledOperationIDs = Set<UUID>()
    private var expirationProtectedOperationIDs = Set<UUID>()
    private var submissionOperationIDsByID = [UUID: Set<UUID>]()
    private var activeIdentifier: String?

    func submit(
        _ operations: [GalleryCacheOperation]
    ) async -> [GalleryCacheOperation] {
        let submissionID = UUID()
        submissionOperationIDsByID[submissionID] = Set(operations.map(\.id))
        defer {
            submissionOperationIDsByID.removeValue(forKey: submissionID)
            pruneCancelledOperations()
        }

        let currentItems = await GalleryCacheManager.shared.items(for: operations)
        let validated = currentItems.filter {
            !cancelledOperationIDs.contains($0.0.id)
        }
        guard !validated.isEmpty else { return [] }

        if let activeIdentifier,
           var ticket = ticketsByIdentifier[activeIdentifier],
           !ticket.isExpired
        {
            var appendedOperations = [GalleryCacheOperation]()
            for (operation, item) in validated
            where ticket.itemsByOperationID[operation.id] == nil {
                ticket.pendingOperations.append(operation)
                ticket.itemsByOperationID[operation.id] = item
                appendedOperations.append(operation)
            }
            let shouldActivate = ticket.isRunning && !appendedOperations.isEmpty
            ticketsByIdentifier[activeIdentifier] = ticket
            if shouldActivate {
                await GalleryCacheManager.shared.activatePrioritized(
                    appendedOperations,
                    appending: true
                )
            }
            return []
        }

        let identifier = taskIdentifier()
        guard registerHandler(identifier: identifier) else {
            return validated.map(\.0)
        }
        let firstProgress = ActivityProgress(item: validated[0].1)
        let ticket = Ticket(
            identifier: identifier,
            pendingOperations: validated.map(\.0),
            currentOperation: nil,
            itemsByOperationID: Dictionary(
                uniqueKeysWithValues: validated.map { ($0.0.id, $0.1) }
            )
        )
        ticketsByIdentifier[identifier] = ticket
        activeIdentifier = identifier

        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: firstProgress.title,
            subtitle: firstProgress.subtitle
        )
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            return []
        } catch {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            ticketsByIdentifier.removeValue(forKey: identifier)
            if activeIdentifier == identifier {
                activeIdentifier = nil
            }
            Logger.error("Unable to submit cache background task: \(error)")
            return validated.map(\.0)
        }
    }

    func cancel(operationID: UUID) async {
        await cancel(operationIDs: [operationID])
    }

    func cancel(operationIDs: [UUID]) async {
        let operationIDs = Set(operationIDs)
        guard !operationIDs.isEmpty else { return }
        recordCancelledOperations(operationIDs)
        await GalleryCacheManager.shared.discardOperationOutcomes(
            operationIDs: operationIDs
        )

        for identifier in Array(ticketsByIdentifier.keys) {
            guard var ticket = ticketsByIdentifier[identifier] else { continue }
            let oldPendingCount = ticket.pendingOperations.count
            if ticket.isRunning {
                if ticket.pendingOperations.contains(where: {
                    operationIDs.contains($0.id)
                }) {
                    ticket.hadFailure = true
                }
            } else {
                ticket.pendingOperations.removeAll { operationIDs.contains($0.id) }
            }
            if !ticket.isRunning,
               ticket.pendingOperations.count != oldPendingCount
            {
                ticket.hadFailure = true
            }
            ticketsByIdentifier[identifier] = ticket

            if !ticket.isRunning,
               ticket.currentOperation == nil,
               ticket.pendingOperations.isEmpty
            {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
                ticketsByIdentifier.removeValue(forKey: identifier)
                if activeIdentifier == identifier {
                    activeIdentifier = nil
                }
            }
        }
    }

    private func registerHandler(identifier: String) -> Bool {
        guard !registeredIdentifiers.contains(identifier) else { return true }
        let didRegister = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { task in
            let identifier = task.identifier
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            task.expirationHandler = {
                Task { await Self.shared.expire(identifier: identifier) }
            }
            Task {
                await Self.shared.handle(task, identifier: identifier)
            }
        }
        guard didRegister else {
            Logger.error("Unable to register cache background task: \(identifier)")
            return false
        }
        registeredIdentifiers.insert(identifier)
        return true
    }

    private func recordCancelledOperations(_ operationIDs: Set<UUID>) {
        cancelledOperationIDs.formUnion(operationIDs)
        pruneCancelledOperations()
    }

    private func pruneCancelledOperations() {
        var protectedOperationIDs = expirationProtectedOperationIDs
        for operationIDs in submissionOperationIDsByID.values {
            protectedOperationIDs.formUnion(operationIDs)
        }
        cancelledOperationIDs.formIntersection(protectedOperationIDs)
    }

    private func expire(identifier: String) async {
        guard var ticket = ticketsByIdentifier[identifier],
              !ticket.isExpired
        else { return }
        ticket.isExpired = true
        ticket.hadFailure = true
        let operations = [ticket.currentOperation].compactMap { $0 }
            + ticket.pendingOperations
        let operationIDs = Set(operations.map(\.id))
        expirationProtectedOperationIDs.formUnion(operationIDs)
        recordCancelledOperations(operationIDs)
        ticket.pendingOperations.removeAll()
        ticketsByIdentifier[identifier] = ticket
        if activeIdentifier == identifier {
            activeIdentifier = nil
        }

        let cleanupTask = Task {
            await GalleryCacheManager.shared.discardOperationOutcomes(
                operationIDs: Set(operations.map(\.id))
            )
            for operation in operations {
                await GalleryCacheManager.shared.pause(
                    gid: operation.gid,
                    expectedOperationID: operation.id
                )
            }
            for operation in operations {
                let updates = await GalleryCacheManager.shared.operationUpdates(
                    for: operation
                )
                for await event in updates {
                    if case .finished = event { break }
                }
            }
        }
        expirationCleanupTasks[identifier] = cleanupTask
        await cleanupTask.value
        expirationCleanupTasks.removeValue(forKey: identifier)
        expirationProtectedOperationIDs.subtract(operationIDs)
        pruneCancelledOperations()
    }

    private func handle(
        _ task: BGContinuedProcessingTask,
        identifier: String
    ) async {
        guard beginHandling(identifier: identifier) else {
            if isExpired(identifier: identifier) {
                await waitForExpirationCleanup(identifier: identifier)
                discardExpiredTicket(identifier: identifier)
            }
            task.expirationHandler = nil
            task.setTaskCompleted(success: false)
            return
        }
        update(task, identifier: identifier)
        let queuedOperations = pendingOperations(identifier: identifier)
        await GalleryCacheManager.shared.activatePrioritized(
            queuedOperations,
            appending: false
        )

        while let operation = nextOperation(identifier: identifier) {
            await GalleryCacheManager.shared.activate([operation])
            let stream = await GalleryCacheManager.shared.operationUpdates(for: operation)
            var receivedFinishedEvent = false

            for await event in stream {
                switch event {
                case .progress(let item):
                    recordProgress(
                        item,
                        operationID: operation.id,
                        identifier: identifier
                    )
                    update(task, identifier: identifier)

                case .finished(let didSucceed):
                    finishCurrentOperation(
                        operation,
                        identifier: identifier,
                        success: didSucceed
                    )
                    receivedFinishedEvent = true
                }
                if receivedFinishedEvent { break }
            }

            if !receivedFinishedEvent {
                await GalleryCacheManager.shared.pause(
                    gid: operation.gid,
                    expectedOperationID: operation.id
                )
                finishCurrentOperation(
                    operation,
                    identifier: identifier,
                    success: false
                )
            }
        }

        if isExpired(identifier: identifier) {
            await waitForExpirationCleanup(identifier: identifier)
        }
        let success = finishTicket(identifier: identifier)
        task.expirationHandler = nil
        task.setTaskCompleted(success: success)
    }

    private func beginHandling(identifier: String) -> Bool {
        guard var ticket = ticketsByIdentifier[identifier],
              !ticket.isRunning,
              !ticket.isExpired
        else { return false }
        ticket.isRunning = true
        ticketsByIdentifier[identifier] = ticket
        return true
    }

    private func discardExpiredTicket(identifier: String) {
        guard ticketsByIdentifier[identifier]?.isExpired == true else { return }
        ticketsByIdentifier.removeValue(forKey: identifier)
    }

    private func waitForExpirationCleanup(identifier: String) async {
        await expirationCleanupTasks[identifier]?.value
    }

    private func isExpired(identifier: String) -> Bool {
        ticketsByIdentifier[identifier]?.isExpired == true
    }

    private func nextOperation(identifier: String) -> GalleryCacheOperation? {
        guard var ticket = ticketsByIdentifier[identifier],
              !ticket.isExpired,
              ticket.currentOperation == nil,
              !ticket.pendingOperations.isEmpty
        else { return nil }
        let operation = ticket.pendingOperations.removeFirst()
        ticket.currentOperation = operation
        ticketsByIdentifier[identifier] = ticket
        return operation
    }

    private func pendingOperations(
        identifier: String
    ) -> [GalleryCacheOperation] {
        ticketsByIdentifier[identifier]?.pendingOperations ?? []
    }

    private func recordProgress(
        _ item: GalleryCacheItem,
        operationID: UUID,
        identifier: String
    ) {
        guard var ticket = ticketsByIdentifier[identifier],
              ticket.itemsByOperationID[operationID] != nil
        else { return }
        ticket.itemsByOperationID[operationID] = item
        ticketsByIdentifier[identifier] = ticket
    }

    private func finishCurrentOperation(
        _ operation: GalleryCacheOperation,
        identifier: String,
        success: Bool
    ) {
        guard var ticket = ticketsByIdentifier[identifier],
              ticket.currentOperation?.id == operation.id
        else { return }
        ticket.currentOperation = nil
        ticket.hadFailure = ticket.hadFailure || !success
        ticketsByIdentifier[identifier] = ticket
    }

    private func finishTicket(identifier: String) -> Bool {
        guard let ticket = ticketsByIdentifier.removeValue(forKey: identifier) else {
            return false
        }
        if activeIdentifier == identifier {
            activeIdentifier = nil
        }
        return !ticket.isExpired
            && !ticket.hadFailure
            && ticket.currentOperation == nil
            && ticket.pendingOperations.isEmpty
    }

    private func update(
        _ task: BGContinuedProcessingTask,
        identifier: String
    ) {
        guard var ticket = ticketsByIdentifier[identifier] else { return }
        let progressValues = ticket.itemsByOperationID.values.map(ActivityProgress.init)
        guard let displayedProgress = ticket.currentOperation
            .flatMap({ ticket.itemsByOperationID[$0.id] })
            .map(ActivityProgress.init)
            ?? ticket.pendingOperations.first
                .flatMap({ ticket.itemsByOperationID[$0.id] })
                .map(ActivityProgress.init)
            ?? progressValues.first
        else { return }

        let totalUnitCount = progressValues.reduce(Int64(0)) {
            $0 + $1.totalUnitCount
        }
        let measuredCompletedUnitCount = progressValues.reduce(Int64(0)) {
            $0 + $1.completedUnitCount
        }
        let completedUnitCount = min(
            totalUnitCount,
            max(ticket.reportedCompletedUnitCount, measuredCompletedUnitCount)
        )
        let didChange = displayedProgress != ticket.lastDisplayedProgress
            || totalUnitCount != ticket.lastReportedTotalUnitCount
            || completedUnitCount != ticket.reportedCompletedUnitCount
        guard didChange else { return }

        ticket.lastDisplayedProgress = displayedProgress
        ticket.lastReportedTotalUnitCount = totalUnitCount
        ticket.reportedCompletedUnitCount = completedUnitCount
        ticketsByIdentifier[identifier] = ticket
        task.progress.totalUnitCount = totalUnitCount
        task.progress.completedUnitCount = completedUnitCount
        task.updateTitle(
            displayedProgress.title,
            subtitle: displayedProgress.subtitle
        )
    }

    private func taskIdentifier() -> String {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "dev.ehpanda"
        let operationIdentifier = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        return [
            bundleIdentifier,
            "cache",
            operationIdentifier
        ].joined(separator: ".")
    }
}

private extension String {
    func prefixUTF8Bytes(_ maximumByteCount: Int) -> String {
        var result = ""
        var byteCount = 0
        for character in self {
            let value = String(character)
            let valueByteCount = value.utf8.count
            guard byteCount + valueByteCount <= maximumByteCount else { break }
            result.append(character)
            byteCount += valueByteCount
        }
        return result
    }
}
