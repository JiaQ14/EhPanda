//
//  ReaderTranslation.swift
//  EhPanda
//

import Kingfisher
import ImageIO
import NaturalLanguage
import SwiftUI
import Translation
import Vision

enum ReaderTextMode: String, Codable {
    case off, liveText, translation
}

struct ReaderTranslationPage: Hashable {
    let url: URL
    let revision: UUID
    let sourceHint: String?
    let target: String
    var crop: ReaderCrop = .off
    var gid: String?
    var index: Int?
    var session: Int? = BrowsingSession.recordingID

    static func languageID(_ identifier: String) -> String {
        let language = Locale.Language(identifier: identifier)
        if language.languageCode == .chinese {
            return language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
        }
        return language.languageCode?.identifier ?? identifier
    }

    static var appLanguage: String {
        languageID(Bundle.main.preferredLocalizations.first ?? "en")
    }

    static func sourceHint(for language: Language?) -> String? {
        guard let language, language != .invalid, language != .other else { return nil }
        return language.abbreviation.lowercased()
    }
}

struct ReaderTextBlock: Codable, Equatable, Sendable {
    let text: String
    // Normalized to the displayed image, with the origin at the top left.
    let rect: CGRect
    var vertical = false
    var paper = ReaderPaper.white
    var availableRect: CGRect?

    static func recognize(_ image: UIImage, hint: String?) async throws -> [Self] {
        guard let cgImage = image.cgImage else { return [] }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeightFraction = 0.006
        request.automaticallyDetectsLanguage = true
        if let hint {
            let languages = request.supportedRecognitionLanguages.filter { $0.languageCode?.identifier == hint }
            if !languages.isEmpty {
                request.recognitionLanguages = languages + request.recognitionLanguages.filter {
                    $0.languageCode?.identifier != hint
                }
            }
        }
        let orientation: CGImagePropertyOrientation = switch image.imageOrientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
        let observations = try await request.perform(on: cgImage, orientation: orientation)
        try Task.checkCancellation()
        let lines = observations.compactMap { observation -> Self? in
            let text = normalized(observation.transcript)
            let rect = observation.boundingBox.verticallyFlipped().cgRect
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard observation.confidence >= (text.count <= 2 ? 0.55 : 0.4), !rect.isEmpty,
                  text.rangeOfCharacter(from: .letters) != nil else { return nil }
            // Vision sometimes returns upright Japanese columns with no direction.
            let column = rect.height * image.size.height > 1.6 * rect.width * image.size.width
            let vertical = observation.textDirection == .topToBottom
                || (column && text.count >= 2 && isCJK(text))
            return Self(text: text, rect: rect, vertical: vertical)
        }
        guard !lines.isEmpty else { return [] }
        let sample = ReaderImageSample(image: cgImage, orientation: orientation)
        var blocks = grouped(lines, sample: sample)
        if let sample {
            for index in blocks.indices {
                let rect = blocks[index].rect
                let paper = sample.paper(at: rect)
                blocks[index].paper = paper
                blocks[index].availableRect = sample.availableRect(around: rect, paper: paper)
            }
        }
        return blocks
    }

    static func normalized(_ raw: String) -> String {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard isCJK(text) else { return text }
        return text.replacingOccurrences(
            of: "(?<=[ぁ-ヿ㐀-鿿、。！？]) (?=[ぁ-ヿ㐀-鿿、。！？])", with: "", options: .regularExpression
        )
    }

    private static func isCJK(_ text: String) -> Bool {
        text.range(of: "[ぁ-ヿ㐀-鿿]", options: .regularExpression) != nil
    }

    // Only join nearby lines of comparable type size with substantial overlap
    // along the reading axis. Keep distinct balloons as separate batch items.
    static func grouped(_ lines: [Self], sample: ReaderImageSample? = nil) -> [Self] {
        let sorted = lines.filter { line in
            // Ruby printed beside a column or above a line is a pronunciation guide, not dialogue.
            guard line.text.range(of: "^[ぁ-ヿ]+$", options: .regularExpression) != nil else { return true }
            return !lines.contains { body in
                guard body.text.range(of: "[㐀-鿿]", options: .regularExpression) != nil else { return false }
                let guide = line.rect, base = body.rect
                if body.vertical {
                    return guide.width < base.width * 0.57 && guide.minX >= base.maxX - base.width * 0.1
                        && guide.minX < base.maxX + base.width * 0.42
                        && (base.minY...base.maxY).contains(guide.midY)
                }
                return guide.height < base.height * 0.57 && guide.maxY <= base.minY + base.height * 0.1
                    && guide.maxY > base.minY - base.height * 0.42
                    && (base.minX...base.maxX).contains(guide.midX)
            }
        }.sorted {
            if $0.vertical != $1.vertical { return !$0.vertical }
            if $0.vertical {
                return $0.rect.maxX == $1.rect.maxX ? $0.rect.minY < $1.rect.minY : $0.rect.maxX > $1.rect.maxX
            }
            return $0.rect.minY == $1.rect.minY ? $0.rect.minX < $1.rect.minX : $0.rect.minY < $1.rect.minY
        }
        var groups = [[Self]]()
        for line in sorted {
            var nearest: (index: Int, gap: CGFloat)?
            for (index, group) in groups.enumerated() {
                guard let last = group.last, last.vertical == line.vertical else { continue }
                let prev = last.rect, next = line.rect
                let size = line.vertical ? min(prev.width, next.width) : min(prev.height, next.height)
                let larger = line.vertical ? max(prev.width, next.width) : max(prev.height, next.height)
                let gap = line.vertical ? prev.minX - next.maxX : next.minY - prev.maxY
                let overlap = line.vertical
                    ? min(prev.maxY, next.maxY) - max(prev.minY, next.minY)
                    : min(prev.maxX, next.maxX) - max(prev.minX, next.minX)
                let length = line.vertical ? min(prev.height, next.height) : min(prev.width, next.width)
                guard larger <= size * 1.65, gap > -size * 0.35, gap < size * 0.85,
                      overlap >= length * 0.5, gap < (nearest?.gap ?? .infinity) else { continue }
                if gap > 0, let sample, sample.separates(last, line) { continue }
                nearest = (index, gap)
            }
            if let nearest {
                groups[nearest.index].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { lines in
            let vertical = lines[0].vertical
            let rect = lines.reduce(CGRect.null) { $0.union($1.rect) }
            let parts = lines.map(\.text)
            let separator = parts.contains(where: isCJK) ? "" : " "
            let joined = parts.dropFirst().reduce(parts[0]) { previous, next in
                if previous.hasSuffix("-"), next.first?.isLowercase == true {
                    return String(previous.dropLast()) + next
                }
                return previous + separator + next
            }
            return Self(text: joined, rect: rect, vertical: vertical)
        }
    }

    static func sourceLanguage(for blocks: [Self], hint: String?) -> String? {
        let text = blocks.map(\.text).joined(separator: "\n")
        if text.range(of: "[ぁ-ゖァ-ヶ]{2,}", options: .regularExpression) != nil { return "ja" }
        if text.range(of: "[가-힣]{2,}", options: .regularExpression) != nil { return "ko" }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let detected = recognizer.dominantLanguage else { return hint }
        let language = ReaderTranslationPage.languageID(detected.rawValue)
        // A short string of kanji alone isn't enough evidence to override a Japanese tag.
        if let hint, hint != "zh", language != hint {
            let confidence = recognizer.languageHypotheses(withMaximum: 2)[detected] ?? 0
            if text.count < 14 || confidence < 0.85 { return hint }
        }
        return language
    }
}

struct ReaderTranslationBatch: Identifiable {
    let id = UUID()
    let page: ReaderTranslationPage
    let source: String
    let blocks: [ReaderTextBlock]

    var configuration: TranslationSession.Configuration {
        var configuration = TranslationSession.Configuration(
            source: .init(identifier: source), target: .init(identifier: page.target)
        )
        if #available(iOS 26.4, *) { configuration.preferredStrategy = .highFidelity }
        return configuration
    }

    func translate(using session: TranslationSession) async throws -> [ReaderTextBlock] {
        try Task.checkCancellation()
        let requests = blocks.enumerated().map {
            TranslationSession.Request(sourceText: $0.element.text, clientIdentifier: String($0.offset))
        }
        let responses = try await session.translations(from: requests)
        try Task.checkCancellation()
        return translatedBlocks(from: responses)
    }

    func translatedBlocks(from responses: [TranslationSession.Response]) -> [ReaderTextBlock] {
        responses.compactMap { response in
            guard let id = response.clientIdentifier, let index = Int(id), blocks.indices.contains(index)
            else { return nil }
            let original = blocks[index]
            let translation = ReaderTextBlock.normalized(response.targetText)
            guard !translation.isEmpty, translation != original.text else { return nil }
            return ReaderTextBlock(text: translation, rect: original.rect, vertical: original.vertical,
                                   paper: original.paper, availableRect: original.availableRect)
        }
    }
}

enum ReaderTranslationResult: Equatable {
    case translated([ReaderTextBlock])
    case noText, sameLanguage, unavailable, failed
}

// One worker per reader. A second visible page takes precedence over speculative work;
// only a visible page can present a system language download prompt.
@MainActor
final class ReaderTranslator: ObservableObject {
    typealias Page = ReaderTranslationPage
    typealias Completion = (ReaderTranslationResult) -> Void
    typealias Recognizer = (UIImage, String?) async throws -> [ReaderTextBlock]
    typealias Translate = (ReaderTranslationBatch) async throws -> [ReaderTextBlock]?

    @Published private(set) var prompt: ReaderTranslationBatch?
    var handleTap: ((CGPoint) -> Bool)?
    private var declined = Set<String>()
    private var cache = [Page: ReaderTranslationResult]()
    private var recent = [Page]()
    private var queue = [Page]()
    private var upcoming = [Page]()
    private var images = [Page: UIImage]()
    private var observers = [Page: [UUID: Completion]]()
    private var uncached = Set<Page>()
    private var active: Page?
    private var worker: Task<Void, Never>?
    private let recognize: Recognizer
    private let translate: Translate
    private let disk: ReaderTranslationCache
    private var promptKey: ReaderTranslationCache.Key?

    init(
        recognize: @escaping Recognizer = ReaderTextBlock.recognize,
        translate: @escaping Translate = ReaderTranslator.translateInstalled,
        disk: ReaderTranslationCache = .shared
    ) {
        self.recognize = recognize
        self.translate = translate
        self.disk = disk
    }

    nonisolated static func translateInstalled(_ batch: ReaderTranslationBatch) async throws -> [ReaderTextBlock]? {
        let source = Locale.Language(identifier: batch.source)
        let target = Locale.Language(identifier: batch.page.target)
        if #available(iOS 26.4, *) {
            let preferred = LanguageAvailability(preferredStrategy: .highFidelity)
            if await preferred.status(from: source, to: target) == .installed {
                let session = TranslationSession(installedSource: source, target: target,
                                                 preferredStrategy: .highFidelity)
                do {
                    return try await batch.translate(using: session)
                } catch {
                    try Task.checkCancellation()
                }
            }
        }
        switch await LanguageAvailability().status(from: source, to: target) {
        case .unsupported: throw TranslationError.unsupportedLanguagePairing
        case .supported: return nil
        case .installed:
            let session = TranslationSession(installedSource: source, target: target)
            return try await batch.translate(using: session)
        @unknown default: throw TranslationError.unsupportedLanguagePairing
        }
    }

    func request(_ page: Page, image: UIImage, id: UUID, completion: @escaping Completion) {
        if let result = cache[page] {
            touch(page)
            completion(result)
            return
        }
        observers[page, default: [:]][id] = completion
        images[page] = image
        guard active != page else { return }
        queue.removeAll { $0 == page }
        queue.append(page)
        if let active, observers[active] == nil { cancelActive() }
        startNext()
    }

    func remove(_ id: UUID, for page: Page) {
        observers[page]?[id] = nil
        guard observers[page]?.isEmpty == true else { return }
        observers[page] = nil
        uncached.remove(page)
        images[page] = nil
        queue.removeAll { $0 == page }
        if active == page {
            cancelActive()
            startNext()
        }
    }

    func prefetch(_ pages: [Page]) {
        let process = ProcessInfo.processInfo
        let suspend = process.isLowPowerModeEnabled
            || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let candidates = pages.prefix(suspend ? 0 : 2)
        if let active, observers[active] == nil, !candidates.contains(active) { cancelActive() }
        upcoming = candidates.filter { cache[$0] == nil && observers[$0] == nil && $0 != active }
        startNext()
    }

    func retry() { declined.removeAll() }

    func purge() {
        prefetch([])
        // Visible and queued pages still need their callbacks, but their work
        // predates the purge and must not refill either cache.
        uncached.formUnion(observers.keys)
        cache.removeAll()
        recent.removeAll()
    }

    func stop() {
        cancelActive()
        queue.removeAll()
        upcoming.removeAll()
        images.removeAll()
        observers.removeAll()
        uncached.removeAll()
        declined.removeAll()
    }

    private func cancelActive() {
        worker?.cancel()
        if let active { images[active] = nil }
        worker = nil
        active = nil
        promptKey = nil
        if prompt != nil { prompt = nil }
    }

    private func touch(_ page: Page) {
        recent.removeAll { $0 == page }
        recent.append(page)
        if recent.count > 40 { cache[recent.removeFirst()] = nil }
    }

    private func startNext() {
        guard active == nil, let page = queue.first ?? upcoming.first else { return }
        queue.removeAll { $0 == page }
        upcoming.removeAll { $0 == page }
        active = page
        worker = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                if images[page] == nil { try await Task.sleep(for: .milliseconds(180)) }
                let detailed = page.crop == .off ? await Self.cachedImage(page.url, displayed: images[page]) : nil
                try Task.checkCancellation()
                guard let image = detailed ?? images[page] else { return finish(page, nil) }
                let key = uncached.contains(page) ? nil : await disk.key(for: page, image: image)
                var cached: ReaderTranslationCache.Entry?
                if let key, !uncached.contains(page) { cached = await disk.read(key) }
                try Task.checkCancellation()
                if let result = cached?.translations[page.target] {
                    return finish(page, .translated(result))
                }
                let blocks: [ReaderTextBlock]
                if let cached {
                    blocks = cached.recognized
                } else {
                    blocks = try await recognize(image, page.sourceHint)
                    if let key, !uncached.contains(page) { await disk.save(key, recognized: blocks) }
                }
                try Task.checkCancellation()
                guard !blocks.isEmpty else { return finish(page, .noText) }
                guard let source = ReaderTextBlock.sourceLanguage(for: blocks, hint: page.sourceHint)
                else { return finish(page, .unavailable) }
                guard source != page.target else { return finish(page, .sameLanguage) }
                let batch = ReaderTranslationBatch(page: page, source: source, blocks: blocks)
                let translated = try await translate(batch)
                try Task.checkCancellation()
                if let translated {
                    if let key, !uncached.contains(page) {
                        await disk.save(key, recognized: blocks, translated: translated)
                    }
                    try Task.checkCancellation()
                    finish(page, .translated(translated))
                } else if observers[page] != nil, !declined.contains(batch.languagePair) {
                    promptKey = key
                    prompt = batch
                } else {
                    finish(page, .failed)
                }
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case TranslationError.unsupportedLanguagePairing, TranslationError.unsupportedSourceLanguage,
                     TranslationError.unsupportedTargetLanguage:
                    finish(page, .unavailable)
                default:
                    finish(page, .failed)
                }
            }
        }
    }

    func complete(_ batch: ReaderTranslationBatch, with result: ReaderTranslationResult) {
        guard prompt?.id == batch.id else { return }
        if result == .failed { declined.insert(batch.languagePair) }
        if case .translated(let translated) = result, let key = promptKey, !uncached.contains(batch.page) {
            Task { [disk] in await disk.save(key, recognized: batch.blocks, translated: translated) }
        }
        promptKey = nil
        prompt = nil
        finish(batch.page, result)
    }

    private func finish(_ page: Page, _ result: ReaderTranslationResult?) {
        active = nil
        worker = nil
        images[page] = nil
        let callbacks = observers.removeValue(forKey: page)
        let mayCache = uncached.remove(page) == nil
        if let result {
            if mayCache, result != .failed && result != .unavailable {
                cache[page] = result
                touch(page)
            }
            callbacks?.values.forEach { $0(result) }
        }
        startNext()
    }

    // Decode an OCR-sized thumbnail from the original, never fetching the network
    // or changing the display processor's memory/disk entries.
    nonisolated static func cachedImage(_ url: URL, displayed: UIImage?) async -> UIImage? {
        let limit = 3072
        let current = displayed?.cgImage.map { max($0.width, $0.height) } ?? 0
        guard current < limit, !Task.isCancelled else { return nil }
        let cache = ImageCache.default
        let file = url.isFileURL ? url : URL(fileURLWithPath: cache.cachePath(forKey: url.cacheKey))
        if FileManager.default.fileExists(atPath: file.path),
           let source = CGImageSourceCreateWithURL(file as CFURL, nil) {
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? Int,
               let height = properties[kCGImagePropertyPixelHeight] as? Int,
               max(width, height) <= current {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
               max(image.width, image.height) > current {
                return UIImage(cgImage: image)
            }
        }
        // A bare file URL can refer to an older revision from before a Files replacement.
        guard !url.isFileURL, !Task.isCancelled,
              let image = cache.retrieveImageInMemoryCache(forKey: url.cacheKey),
              let pixels = image.cgImage, max(pixels.width, pixels.height) > current else { return nil }
        guard max(pixels.width, pixels.height) > limit else { return image }
        // UIKit takes points here; ImageIO and the OCR budget use pixels.
        let points = CGFloat(limit) / image.scale
        return image.preparingThumbnail(of: CGSize(width: points, height: points))
    }
}

private extension ReaderTranslationBatch {
    var languagePair: String { source + ":" + page.target }
}

struct ReaderTranslationHost: View {
    @ObservedObject var translator: ReaderTranslator

    var body: some View {
        if let batch = translator.prompt {
            Color.clear
                .allowsHitTesting(false)
                .translationTask(batch.configuration) { session in
                    do {
                        let blocks = try await batch.translate(using: session)
                        translator.complete(batch, with: .translated(blocks))
                    } catch {
                        translator.complete(batch, with: .failed)
                    }
                }
                .id(batch.id)
        }
    }
}
