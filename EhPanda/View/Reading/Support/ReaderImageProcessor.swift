//
//  ReaderImageProcessor.swift
//  EhPanda
//

import ImageIO
import Kingfisher
import UIKit
import UniformTypeIdentifiers

enum ReaderAnimatedImageFormat: Equatable {
    case gif
    case webP

    init?(data: Data) {
        if data.starts(with: [0x47, 0x49, 0x46]) {
            self = .gif
        } else if data.count >= 12,
                  data.starts(with: [0x52, 0x49, 0x46, 0x46]),
                  data.dropFirst(8).prefix(4).elementsEqual([0x57, 0x45, 0x42, 0x50])
        {
            self = .webP
        } else {
            return nil
        }
    }

    var typeIdentifier: String {
        switch self {
        case .gif:
            return UTType.gif.identifier
        case .webP:
            return UTType.webP.identifier
        }
    }
}

struct ReaderAnimatedImageData {
    let format: ReaderAnimatedImageFormat
    let data: Data

    init?(data: Data) {
        guard let format = ReaderAnimatedImageFormat(data: data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 1
        else {
            return nil
        }
        self.format = format
        self.data = data
    }

    init?(image: UIImage) {
        guard let data = image.kf.frameSource?.data else { return nil }
        self.init(data: data)
    }
}

extension ReadingImageModel {
    func processor(for url: URL, targetPixelSize: CGSize) -> ReaderImageProcessor {
        ReaderImageProcessor(
            targetPixelSize: targetPixelSize, crop: crop,
            sourceKey: url.cacheKey + "|" + (revision?.uuidString ?? ""),
            fileRevision: url.isFileURL ? revision : nil
        )
    }
}

// Serialize speculative work across windows, separate from Kingfisher's demand queue.
actor ReaderLocalLookahead {
    static let shared = ReaderLocalLookahead()

    func prepare(_ url: URL, processor: ReaderImageProcessor) {
        let size = processor.targetPixelSize
        guard !Task.isCancelled, url.isFileURL, processor.fileRevision != nil,
              size.width > 0, size.height > 0, max(size.width, size.height) <= 3072
        else { return }
        let cache = KingfisherManager.shared.cache
        let options = KingfisherParsedOptionsInfo([.processor(processor), .cacheMemoryOnly, .backgroundDecode])
        let key = processor.cacheKey(for: url)
        guard cache.retrieveImageInMemoryCache(forKey: key, options: options) == nil else { return }
        // A miss or a rejected input stays a normal on-demand load, never a page failure.
        // Inspect the opened file, not URL resource values cached before a Files replacement.
        let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return }
        defer { close(directory) }
        let fd = openat(directory, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= 12 * 1024 * 1024 else { return }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let length = Int(info.st_size)
        guard !Task.isCancelled, let data = try? file.read(upToCount: length + 1), data.count == length,
              !Task.isCancelled, ReaderAnimatedImageData(data: data) == nil,
              let image = processor.process(item: .data(data), options: options), !Task.isCancelled,
              cache.retrieveImageInMemoryCache(forKey: key, options: options) == nil
        else { return }
        cache.store(image, forKey: key, options: options, toDisk: false)
    }
}

struct ReaderImageProcessor: ImageProcessor {
    let targetPixelSize: CGSize
    var crop: ReaderCrop = .off
    var sourceKey: String?
    var fileRevision: UUID?

    private static let margins: NSCache<NSString, NSValue> = {
        let cache = NSCache<NSString, NSValue>()
        cache.countLimit = 1024
        return cache
    }()

    // Kingfisher also looks up the unprocessed original, without our processor identifier.
    func cacheKey(for url: URL) -> String {
        guard url.isFileURL, let fileRevision else { return url.cacheKey }
        return sourceKey ?? url.cacheKey + "|" + fileRevision.uuidString
    }

    var identifier: String {
        let width = Int(targetPixelSize.width.rounded())
        let height = Int(targetPixelSize.height.rounded())
        return "com.ehpanda.reader-image-v1-\(width)x\(height)" + (crop == .off ? "" : "-" + crop.rawValue)
            + (fileRevision.map { "-" + $0.uuidString } ?? "")
    }

    func process(
        item: ImageProcessItem,
        options: KingfisherParsedOptionsInfo
    ) -> UIImage? {
        switch item {
        case .data(let data):
            if let image = makeAnimatedImage(data: data, options: options) {
                return image
            }
            return processStatic(item: item, options: options)

        case .image(let image):
            if let data = image.kf.frameSource?.data,
               let animatedImage = makeAnimatedImage(data: data, options: options)
            {
                return animatedImage
            }
            return processStatic(item: item, options: options)
        }
    }

    private func makeAnimatedImage(
        data: Data,
        options: KingfisherParsedOptionsInfo
    ) -> UIImage? {
        guard let source = ReaderAnimatedImageFrameSource(
            data: data,
            targetPixelSize: targetPixelSize
        )
        else {
            return nil
        }
        return KingfisherWrapper<UIImage>.animatedImage(
            source: source,
            options: ImageCreatingOptions(
                scale: options.scaleFactor,
                preloadAll: options.preloadAllAnimationData,
                onlyFirstFrame: options.onlyLoadFirstFrame
            )
        )
    }

    private func processStatic(
        item: ImageProcessItem,
        options: KingfisherParsedOptionsInfo
    ) -> UIImage? {
        guard targetPixelSize.width > 0, targetPixelSize.height > 0 else {
            return DefaultImageProcessor.default.process(
                item: item,
                options: options
            )
        }
        let image = cachedThumbnail(item, scale: options.scaleFactor)
            ?? DownsamplingImageProcessor(size: targetPixelSize).process(item: item, options: options)
        guard crop != .off, let image, let raw = image.cgImage, image.imageOrientation == .up,
              let bounds = Self.contentRect(raw, mode: crop, sourceKey: sourceKey),
              let cropped = raw.cropping(to: bounds)
        else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: .up)
    }

    // The Kingfisher downsampler re-encodes .image inputs as full-size PNGs before decoding them.
    private func cachedThumbnail(_ item: ImageProcessItem, scale: CGFloat) -> UIImage? {
        guard case .image(let image) = item, image.imageOrientation == .up,
              let raw = image.cgImage, raw.bitsPerComponent == 8,
              let space = raw.colorSpace, space.model == .rgb,
              image.kf.frameSource == nil, image.images == nil else { return nil }
        let limit = targetPixelSize.maximumDimension * scale
        guard limit.isFinite, limit >= 1, limit == limit.rounded() else { return nil }
        let longest = CGFloat(max(raw.width, raw.height))
        if longest <= limit {
            guard let ready = image.preparingForDisplay()?.cgImage else { return nil }
            return UIImage(cgImage: ready, scale: scale, orientation: .up)
        }
        // Keep ImageIO's subsampling and tie-breaking for 2:1 or greater reductions and half pixels.
        guard longest < 2 * limit else { return nil }
        let short = CGFloat(min(raw.width, raw.height)) * limit / longest
        guard abs(short - short.rounded()) < 0.5 else { return nil }
        let width = raw.width >= raw.height ? Int(limit) : Int(short.rounded())
        let height = raw.height >= raw.width ? Int(limit) : Int(short.rounded())
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let thumbnail = context.makeImage() else { return nil }
        return UIImage(cgImage: thumbnail, scale: scale, orientation: .up)
    }

    // Keep the 224-point edge measurements (including no-crop results) across rotations and resizes.
    static func contentRect(_ image: CGImage, mode: ReaderCrop, sourceKey: String? = nil) -> CGRect? {
        let side = 224
        guard mode != .off, image.width >= side, image.height >= side else { return nil }
        let key = sourceKey.map { $0 as NSString }
        let edges: UIEdgeInsets
        if let key, let cached = margins.object(forKey: key) {
            edges = cached.uiEdgeInsetsValue
        } else {
            guard let measured = measureEdges(image, side: side) else { return nil }
            edges = measured
            if let key { margins.setObject(NSValue(uiEdgeInsets: edges), forKey: key) }
        }
        func inset(_ edge: CGFloat, _ size: Int) -> Int {
            let units = mode == .light ? min(12, Int(edge) - 6) : min(24, Int(edge) - 3)
            return max(0, units * size / side)
        }
        let x = inset(edges.left, image.width), y = inset(edges.top, image.height)
        let width = image.width - x - inset(edges.right, image.width)
        let height = image.height - y - inset(edges.bottom, image.height)
        guard width < image.width || height < image.height else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func measureEdges(_ image: CGImage, side: Int) -> UIEdgeInsets? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.interpolationQuality = .high
        context.draw(image, in: frame)
        var left = side, right = side, top = side, bottom = side, ink = 0
        for y in 0..<side {
            for x in 0..<side where bytes[y * side + x] < 245 {
                ink += 1
                left = min(left, x)
                right = min(right, side - x - 1)
                top = min(top, y)
                bottom = min(bottom, side - y - 1)
            }
        }
        guard ink > side, left + right < side / 2, top + bottom < side / 2 else { return .zero }
        return UIEdgeInsets(top: CGFloat(top), left: CGFloat(left), bottom: CGFloat(bottom), right: CGFloat(right))
    }
}

struct ReaderImageCacheSerializer: CacheSerializer {
    private let defaultSerializer = DefaultCacheSerializer.default

    func data(with image: UIImage, original: Data?) -> Data? {
        if let original, ReaderAnimatedImageData(data: original) != nil {
            return original
        }
        if let animatedData = ReaderAnimatedImageData(image: image)?.data {
            return animatedData
        }
        return defaultSerializer.data(with: image, original: original)
    }

    func image(
        with data: Data,
        options: KingfisherParsedOptionsInfo
    ) -> UIImage? {
        if ReaderAnimatedImageData(data: data) != nil {
            let processor = options.processor as? ReaderImageProcessor
                ?? ReaderImageProcessor(targetPixelSize: .zero)
            return processor.process(item: .data(data), options: options)
        }
        return defaultSerializer.image(with: data, options: options)
    }
}

private struct ReaderAnimatedImageFrameSource: ImageFrameSource {
    let data: Data?
    let imageSource: CGImageSource
    let targetPixelSize: CGSize
    let format: ReaderAnimatedImageFormat

    init?(data: Data, targetPixelSize: CGSize) {
        guard let format = ReaderAnimatedImageFormat(data: data),
              let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(imageSource) > 1
        else {
            return nil
        }
        self.data = data
        self.imageSource = imageSource
        self.targetPixelSize = targetPixelSize
        self.format = format
    }

    var frameCount: Int {
        CGImageSourceGetCount(imageSource)
    }

    func frame(at index: Int, maxSize: CGSize?) -> CGImage? {
        let maximumPixelSize = [
            targetPixelSize.maximumDimension,
            maxSize?.maximumDimension ?? 0
        ]
        .filter { $0 > 0 }
        .min()

        guard let maximumPixelSize else {
            return CGImageSourceCreateImageAtIndex(imageSource, index, nil)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(
            imageSource,
            index,
            options as CFDictionary
        )
    }

    func duration(at index: Int) -> TimeInterval {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(
            imageSource,
            index,
            nil
        ) as? [CFString: Any]
        else {
            return Self.defaultFrameDuration
        }

        let dictionaryKey: CFString
        let unclampedDelayKey: CFString
        let delayKey: CFString
        switch format {
        case .gif:
            dictionaryKey = kCGImagePropertyGIFDictionary
            unclampedDelayKey = kCGImagePropertyGIFUnclampedDelayTime
            delayKey = kCGImagePropertyGIFDelayTime
        case .webP:
            dictionaryKey = kCGImagePropertyWebPDictionary
            unclampedDelayKey = kCGImagePropertyWebPUnclampedDelayTime
            delayKey = kCGImagePropertyWebPDelayTime
        }

        guard let frameProperties = properties[dictionaryKey]
                as? [CFString: Any]
        else {
            return Self.defaultFrameDuration
        }
        let duration = (
            frameProperties[unclampedDelayKey]
                ?? frameProperties[delayKey]
        ) as? NSNumber
        guard let duration else {
            return Self.defaultFrameDuration
        }
        return duration.doubleValue > 0.011
            ? duration.doubleValue
            : Self.defaultFrameDuration
    }

    private static let defaultFrameDuration: TimeInterval = 0.1
}

private extension CGSize {
    var maximumDimension: CGFloat {
        max(width, height)
    }
}
