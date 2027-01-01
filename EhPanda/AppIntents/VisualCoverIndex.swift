//
//  VisualCoverIndex.swift
//  EhPanda
//

import Foundation
import ImageIO
import Kingfisher
import Vision

// Vision's semantic distance can change significantly when the very same
// cover is resampled. Verify a short list using contrast-normalized structure.
struct CoverVerification {
    private static let side = 16
    private static let insets: [CGFloat] = [0.02, 0.04, 0.06, 0.08, 0.10, 0.12, 0.16, 0.20]
    private let image: CGImage
    // Both passes compare the same source. Cache even a rejected (low-contrast)
    // query, but avoid sampling an image when there is nothing to compare.
    private lazy var query = Query(image)

    init(image: CGImage) {
        self.image = image
    }

    struct Pattern: Sendable {
        private let values: [Float]

        init?(_ image: CGImage, inset: CGFloat = 0) {
            guard let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ), let buffer = context.data else { return nil }
            let size = CGFloat(side) / (1 - 2 * inset)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: -size * inset, y: -size * inset, width: size, height: size))
            let count = side * side
            let pixels = UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: count)
            let samples = withExtendedLifetime(context) { pixels.map { Float($0) } }
            let mean = samples.reduce(0, +) / Float(count)
            let centered = samples.map { $0 - mean }
            let norm = centered.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard norm >= 12 * Float(side) else { return nil }
            values = centered.map { $0 / norm }
        }

        func correlation(to other: Self) -> Float {
            var product: Float = 0
            for index in values.indices { product += values[index] * other.values[index] }
            return min(1, product)
        }
    }

    struct Query: Sendable {
        private let full: Pattern
        private let crops: [Pattern]
        private let aspect: CGFloat

        init?(_ image: CGImage) {
            guard let pattern = Pattern(image) else { return nil }
            full = pattern
            crops = insets.compactMap { Pattern(image, inset: $0) }
            aspect = CGFloat(image.width) / CGFloat(image.height)
        }

        func similarity(to cover: CGImage) -> Double {
            guard let reference = Pattern(cover) else { return 0 }
            var best = full.correlation(to: reference)
            // Permit a narrow border around the selected image or a centre
            // crop of the book, but never compare two cropped fragments.
            for crop in crops { best = max(best, crop.correlation(to: reference)) }
            for inset in insets where best < 0.98 {
                if let crop = Pattern(cover, inset: inset) {
                    best = max(best, full.correlation(to: crop))
                }
            }
            return Double(best)
        }

        // A screen grab of a tall page may show only its top, middle or bottom.
        // Require at least 40% of the page; small repeated panels are ambiguous.
        func pageSimilarity(to page: CGImage) -> Double {
            var best = similarity(to: page)
            let width = CGFloat(page.width)
            let height = CGFloat(page.height)
            let cropWidth = min(width, height * aspect)
            let cropHeight = min(height, width / aspect)
            let fraction = cropWidth * cropHeight / (width * height)
            guard best < 0.98, (0.4...0.97).contains(fraction) else { return best }
            for step in 0...4 {
                let offset = CGFloat(step) / 4
                let rect = CGRect(x: (width - cropWidth) * offset, y: (height - cropHeight) * offset,
                                  width: cropWidth, height: cropHeight)
                if let region = page.cropping(to: rect.integral), let sample = Pattern(region) {
                    best = max(best, Double(full.correlation(to: sample)))
                }
            }
            return best
        }
    }

    static func cachedFile(for url: URL) -> URL? {
        let cache = ImageCache.default
        guard cache.diskStorage.isCached(forKey: url.cacheKey) else { return nil }
        return URL(fileURLWithPath: cache.cachePath(forKey: url.cacheKey))
    }

    mutating func cachedPages(
        pages: [DatabaseClient.VisualPage],
        resolve: (URL) -> URL? = cachedFile(for:)
    ) -> [String: Double] {
        guard !pages.isEmpty, let query else { return [:] }
        let deadline = ContinuousClock.now + .milliseconds(450)
        var scores = [String: Double]()
        var compared = 0
        for page in pages {
            guard !Task.isCancelled else { return [:] }
            guard compared < 48, ContinuousClock.now < deadline else { break }
            guard let url = resolve(page.url), url.isFileURL, let preview = Self.thumbnail(url) else { continue }
            compared += 1
            scores[page.gid] = max(scores[page.gid] ?? 0, query.pageSimilarity(to: preview))
        }
        return Self.confirmed(scores).filter { $0.value >= 0.90 }
    }

    private static func thumbnail(_ url: URL) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 224
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // Keep one extra batch for files replaced or removed after the snapshot.
    // Unindexed covers and equal distances use the same ID tie-break as the final ranking.
    static func shortlist(
        ids: some Sequence<String>, distances: [String: Double]
    ) -> [String] {
        let limit = 48
        var best = [(distance: Double, id: String)]()
        best.reserveCapacity(limit * 2)
        var cutoff: (Double, String)?
        for id in ids {
            let value = distances[id] ?? .infinity
            let candidate = (value.isFinite && value >= 0 ? value : .infinity, id)
            if let cutoff, candidate >= cutoff { continue }
            best.append(candidate)
            if best.count == limit * 2 {
                best.sort(by: <)
                best.removeLast(limit)
                cutoff = best[limit - 1]
            }
        }
        best.sort(by: <)
        return best.prefix(limit).map(\.id)
    }

    mutating func matches(
        distances: [String: Double], covers: [String: VisualCoverIndex.Snapshot]
    ) -> [String: Double] {
        guard !covers.isEmpty, let query else { return [:] }
        var scores = [String: Double]()
        for key in Self.shortlist(ids: covers.keys, distances: distances) {
            guard !Task.isCancelled else { return [:] }
            guard let cover = covers[key], let preview = Self.thumbnail(cover.url) else { continue }
            scores[key] = query.similarity(to: preview)
            if scores.count == 24 { break }
        }
        return scores
    }

    static func confirmed(_ scores: [String: Double]) -> [String: Double] {
        let ordered = scores.values.sorted(by: >)
        guard let best = ordered.first else { return [:] }
        // Accept near-identical images, or a strong match with a clear lead.
        if best >= 0.94 { return scores.filter { $0.value >= 0.94 } }
        guard best >= 0.82, best - (ordered.dropFirst().first ?? 0) >= 0.08 else { return [:] }
        return scores.filter { $0.value == best }
    }
}

actor VisualCoverIndex {
    static let shared = VisualCoverIndex()
    typealias Snapshot = GalleryCacheItem.CoverFile.Snapshot

    struct Entry: Codable {
        let revision: String
        let feature: FeaturePrintObservation
    }

    // Capture before fetching the library: two snapshots can arrive out of order.
    struct Request {
        let started = ContinuousClock.now
        let session = BrowsingSession.recordingID
    }

    private let file: URL
    private let now: @Sendable () -> ContinuousClock.Instant
    private let extract: @Sendable (URL) async -> FeaturePrintObservation?
    private var entries = [String: Entry]()
    private var loaded = false
    private var generation = 0
    private var worker: Task<Void, Never>?
    private var idleWaiters = [UUID: AsyncStream<Void>.Continuation]()
    private var latest: Request?
    private var requested = [String: String]()
    private var retryAfter = [String: ContinuousClock.Instant]()
    private var needsSave = false

    init(
        file: URL = URL.cachesDirectory.appending(path: "VisualCovers-v1.plist"),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        extract: @escaping @Sendable (URL) async -> FeaturePrintObservation? = {
            try? await GenerateImageFeaturePrintRequest(.revision2).perform(on: $0)
        }
    ) {
        self.file = file
        self.now = now
        self.extract = extract
    }

    static func covers(_ items: [GalleryCacheItem]) -> [String: Snapshot] {
        var files = [String: GalleryCacheItem.CoverFile]()
        for item in items where item.isLibraryBook {
            files[item.id] = item.coverFile
        }
        return GalleryCacheItem.CoverFile.snapshots(files)
    }

    func clear() {
        latest = Request()
        generation &+= 1
        worker?.cancel()
        finishWorker()
        requested.removeAll()
        retryAfter.removeAll()
        entries.removeAll()
        needsSave = false
        loaded = true
        try? FileManager.default.removeItem(at: file)
    }

    func refresh(_ covers: [String: Snapshot], request: Request) {
        guard !Task.isCancelled, AppIntentPreferences.enablesVisualSearch, BrowsingSession.canRecord(request.session),
              latest.map({ request.started > $0.started }) ?? true else { return }
        let sameSession = latest?.session == request.session
        latest = request
        let revisions = covers.mapValues(\.revision)
        let unchanged = requested == revisions
        if unchanged && sameSession && worker != nil { return }
        if unchanged && loaded && worker == nil && !needsSave && entries.count == covers.count { return }
        if !loaded {
            loaded = true
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe),
               let stored = try? PropertyListDecoder().decode([String: Entry].self, from: data) {
                entries = stored
            }
        }
        generation &+= 1
        let token = generation
        worker?.cancel()
        if !unchanged || !sameSession || entries.count > covers.count {
            retryAfter = retryAfter.filter { revisions[$0.key] != nil && requested[$0.key] == revisions[$0.key] }
            requested = revisions
            let oldCount = entries.count
            entries = entries.filter { revisions[$0.key] == $0.value.revision }
            if oldCount != entries.count { needsSave = true }
        }
        if needsSave { save() }
        let instant = now()
        let missing = covers.filter {
            entries[$0.key] == nil && (retryAfter[$0.key] ?? instant) <= instant
        }
        guard !missing.isEmpty else { return finishWorker() }
        worker = Task(priority: .utility) {
            await build(missing, generation: token, session: request.session)
        }
    }

    // Index the full shelf in the background. A query can use completed entries
    // while the rest are still being computed.
    private func build(_ missing: [String: Snapshot], generation token: Int, session: Int?) async {
        defer {
            if generation == token { finishWorker() }
        }
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == token && BrowsingSession.canRecord(session)
                && AppIntentPreferences.enablesVisualSearch
        }
        // Geometric checkpoints keep interrupted work without rewriting a large
        // library on every cover.
        var checkpoint = max(16, entries.count)
        var completed = 0
        for (id, cover) in missing {
            guard isCurrent() else { return }
            let result = await extract(cover.url)
            guard isCurrent() else { return }
            guard let feature = result else {
                // Failed decodes are transient. Never persist a negative entry.
                retryAfter[id] = now() + .seconds(30)
                continue
            }
            retryAfter[id] = nil
            entries[id] = Entry(revision: cover.revision, feature: feature)
            needsSave = true
            completed += 1
            if completed == checkpoint {
                save()
                checkpoint *= 2
            }
        }
        if needsSave && isCurrent() { save() }
    }

    private func save() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            let data = try encoder.encode(entries)
            #if os(macOS) || targetEnvironment(simulator)
            try data.write(to: file, options: .atomic)
            #else
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #endif
            needsSave = false
        } catch {
            // Keep serving in-memory entries and retry on the next refresh.
            needsSave = true
        }
    }

    func distances(to target: FeaturePrintObservation, covers: [String: Snapshot]) -> [String: Double] {
        var result = [String: Double]()
        for (id, cover) in covers {
            guard !Task.isCancelled else { return [:] }
            guard let entry = entries[id], entry.revision == cover.revision else { continue }
            result[id] = try? target.distance(to: entry.feature)
        }
        return result
    }

    var isIndexing: Bool { worker != nil }

    private func finishWorker() {
        worker = nil
        for waiter in idleWaiters.values { waiter.finish() }
        idleWaiters.removeAll()
    }

    func finishPendingWork() async {
        // Each view can stop waiting without cancelling the shared indexer.
        // Follow replacements, not a detached Vision request that may still be running.
        while worker != nil, !Task.isCancelled {
            let id = UUID()
            let (events, completion) = AsyncStream<Void>.makeStream()
            idleWaiters[id] = completion
            for await _ in events {}
            idleWaiters[id] = nil
        }
    }
}
