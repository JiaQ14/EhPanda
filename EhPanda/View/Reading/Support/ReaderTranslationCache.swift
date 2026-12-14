import CryptoKit
import UIKit

// Only normalized text, geometry and sampled paper colors are cached, never images or URLs.
actor ReaderTranslationCache {
    static let shared = ReaderTranslationCache()
    static let didClear = Notification.Name("reader.translationCacheCleared")

    struct Key: Sendable {
        let name: String
        let target: String
        let generation: Int
        let session: Int
    }

    struct Entry: Codable, Sendable {
        let recognized: [ReaderTextBlock]
        var translations: [String: [ReaderTextBlock]] = [:]
    }

    private let directory: URL
    private var generation = 0
    private var writes = 0
    private let byteLimit: Int
    private let files = FileManager.default

    init(directory: URL = URL.cachesDirectory.appending(path: "ReaderText-v1"), byteLimit: Int = 64 * 1024 * 1024) {
        self.directory = directory
        self.byteLimit = byteLimit
    }

    // The reader's refresh UUID is ephemeral. Key the actual OCR input instead, so
    // replacing a file in Downloads invalidates it even when the filename is unchanged.
    func key(for page: ReaderTranslationPage, image: UIImage) -> Key? {
        guard let session = page.session, BrowsingSession.canRecord(session),
              let gid = page.gid, let index = page.index, let cg = image.cgImage,
              !Task.isCancelled else { return nil }
        var hash = SHA256()
        let info = "\(gid):\(index):\(page.sourceHint ?? ""):\(page.crop.rawValue):"
            + "\(cg.width)x\(cg.height):\(image.imageOrientation.rawValue)"
        hash.update(data: Data(info.utf8))
        if page.url.isFileURL, let data = try? Data(contentsOf: page.url, options: .mappedIfSafe) {
            hash.update(data: data)
        } else if let bytes = cg.dataProvider?.data {
            hash.update(data: Data(referencing: bytes as NSData))
        } else {
            return nil
        }
        let name = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return Key(name: name, target: page.target, generation: generation, session: session)
    }

    func read(_ key: Key) -> Entry? {
        guard generation == key.generation, BrowsingSession.canRecord(key.session),
              let data = try? Data(contentsOf: directory.appending(path: key.name)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    func save(_ key: Key, recognized: [ReaderTextBlock], translated: [ReaderTextBlock]? = nil) {
        guard generation == key.generation, BrowsingSession.canRecord(key.session), !Task.isCancelled else { return }
        var entry = read(key) ?? Entry(recognized: recognized)
        if let translated, !translated.isEmpty { entry.translations[key.target] = translated }
        guard let data = try? JSONEncoder().encode(entry), data.count <= byteLimit else { return }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            guard BrowsingSession.canRecord(key.session) else { return }
            try data.write(to: directory.appending(path: key.name), options: [.atomic, .completeFileProtection])
            writes += 1
            if writes == 1 || writes.isMultiple(of: 64) { trim() }
        } catch {
            Logger.error(error)
        }
    }

    private var contents: [(url: URL, bytes: Int, date: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), let size = values.fileSize else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
    }

    var byteCount: Int { contents.reduce(0) { $0 + $1.bytes } }

    private func trim() {
        let entries = contents
        var size = entries.reduce(0) { $0 + $1.bytes }
        guard size > byteLimit else { return }
        for file in entries.sorted(by: { $0.date < $1.date }) {
            try? files.removeItem(at: file.url)
            size -= file.bytes
            if size <= byteLimit * 9 / 10 { break }
        }
    }

    func clear() throws {
        generation &+= 1
        if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
        NotificationCenter.default.post(name: Self.didClear, object: nil)
    }
}
