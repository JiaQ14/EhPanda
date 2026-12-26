// Only compiled into the isolated launch harness, never the app or a device build.
#if targetEnvironment(simulator)
private extension LaunchProbe {
    var localCount: Int { large ? 256 : 16 }
    var localPages: Int { large ? 48 : 8 }
    var pausedCount: Int { environment["EH_PARTIAL_INDEX"] == "1" ? localCount / 8 : 0 }
    var pausedStart: Int { localCount - pausedCount + 1 }

    func direct(_ number: Int, _ kind: String) -> URL {
        URL(string: "https://example.invalid/\(kind)/\(number)/\(localPages)")!
    }

    func seedLocalBooks() throws {
        let files = FileManager.default
        try files.createDirectory(at: Self.localDocuments, withIntermediateDirectories: false)
        guard let root = FileUtil.prepareGalleryCachesDirectoryURL() else { fatalError("No fixture root") }
        let contents = try files.contentsOfDirectory(atPath: root.path)
        precondition(contents.isEmpty)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 254))
        let cover = renderer.pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 180, height: 254))
        }
        let names = Dictionary(uniqueKeysWithValues: (1...localPages).map { ($0, "\($0).png") })
        var entries = [String: GalleryCacheLibraryIndex.DirectoryEntry]()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for number in 1...localCount {
            let gid = String(9_000_000 + number)
            let name = "Download-\(gid)"
            let date = Date(timeIntervalSinceReferenceDate: 700_000_000 - Double(number))
            let directory = root.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            let paused = number >= pausedStart
            var filesByPage = names
            if paused { filesByPage.removeValue(forKey: localPages) }
            for (index, file) in filesByPage {
                let payload = index == 1 ? cover : Data([1])
                try payload.write(to: directory.appendingPathComponent(file, isDirectory: false))
            }
            let gallery = Gallery(
                gid: gid, token: "test", title: "Local \(number)", rating: 0, tags: [], category: .manga,
                pageCount: localPages, postedDate: date, coverURL: nil, galleryURL: nil
            )
            let detail = GalleryDetail(
                gid: gid, title: gallery.title, isFavorited: false, visibility: .yes, rating: 0,
                userRating: 0, ratingCount: 0, category: .manga, language: .japanese, uploader: "",
                postedDate: date, coverURL: nil, favoritedCount: 0, pageCount: localPages,
                sizeCount: 0, sizeType: "", torrentCount: 0
            )
            var item = GalleryCacheItem(
                gallery: gallery, detail: detail, folderName: name, pageCount: localPages, createdDate: date,
                directoryIdentifier: UUID(), status: paused ? .paused : .completed, imageQuality: .standard,
                updatedDate: date, byteCount: Int64(cover.count + filesByPage.count - 1), coverFileName: names[1],
                pageFiles: filesByPage, pageIdentifiers: filesByPage.mapValues { _ in UUID() },
                remoteImageURLs: [:], originalImageURLs: [:]
            )
            if paused {
                item.resumeOnLaunch = false
                item.remoteImageURLs[localPages] = direct(number, "direct")
                item.originalImageURLs[localPages] = direct(number, "original")
            }
            try encoder.encode(item).write(to: directory.appendingPathComponent(GalleryCacheItem.manifestFileName))
            item.remoteImageURLs.removeAll()
            item.originalImageURLs.removeAll()
            guard let fingerprint = GalleryCacheDirectoryFingerprint.capture(at: directory) else {
                fatalError("No fixture fingerprint")
            }
            entries[name] = .init(fingerprint: fingerprint, item: item)
        }
        try GalleryCacheLibraryIndexStore(fileURL: Self.localIndex, maximumByteCount: 64 * 1024 * 1024)
            .save(.init(directories: entries))
        if let schema = environment["EH_LEGACY_INDEX"], schema == "1" || schema == "2" {
            // Emulate the old schema independently of the revision that reads it.
            struct Legacy: Encodable {
                let schemaVersion: Int
                let directories: [String: GalleryCacheLibraryIndex.DirectoryEntry]
            }
            let legacy = JSONEncoder()
            legacy.dateEncodingStrategy = schema == "1" ? .secondsSince1970 : .deferredToDate
            let index = Legacy(schemaVersion: schema == "1" ? 1 : 2, directories: entries)
            try legacy.encode(index).write(to: Self.localIndex, options: .atomic)
        }
    }
}

extension LaunchProbe {
    nonisolated static var localDocuments: URL { root.appendingPathComponent("Documents", isDirectory: true) }
    nonisolated static var localIndex: URL { root.appendingPathComponent("GalleryCacheLibraryIndex-v1.json") }

    func localState(_ books: [GalleryCacheItem]) {
        mark("localState")
        localUpdates += 1
        if localUpdates == 2 { mark("secondState") }
        precondition(books.count == localCount && books[pausedCount].id == "9000001")
        precondition(books.last?.id == String(9_000_000 + localCount - pausedCount))
        precondition(books.dropFirst(pausedCount).allSatisfy {
            $0.status == .completed && $0.pageFiles.count == localPages
        })
        for (offset, book) in books.prefix(pausedCount).enumerated() {
            let number = pausedStart + offset
            precondition(book.id == String(9_000_000 + number) && book.status == .paused && !book.shouldRestore)
            precondition(book.pageFiles.count == localPages - 1 && book.pageFiles[localPages] == nil)
            if localUpdates == 1 {
                precondition(book.remoteImageURLs.isEmpty && book.originalImageURLs.isEmpty)
            } else {
                precondition(book.remoteImageURLs == [localPages: direct(number, "direct")])
                precondition(book.originalImageURLs == [localPages: direct(number, "original")])
            }
        }
    }

    func checkRedaction() {
        guard pausedCount > 0 else { return }
        let store = GalleryCacheLibraryIndexStore(fileURL: Self.localIndex, maximumByteCount: 64 * 1024 * 1024)
        guard let disk = store.load() else { fatalError("Missing index") }
        precondition(localUpdates >= 2 && disk.directories.count == localCount)
        precondition(disk.directories.values.allSatisfy {
            $0.item.remoteImageURLs.isEmpty && $0.item.originalImageURLs.isEmpty
        })
        precondition(disk.directories.values.filter { $0.item.status == .paused }.count == pausedCount)
    }

    func shelfPass(_ local: Bool) {
        if local { downloadPasses += 1 } else { resumePasses += 1 }
    }

    func cardPass(_ local: Bool) {
        if local { downloadCards += 1 } else { resumeCards += 1 }
    }

    func localShelf(_ ids: [String]) {
        precondition(ids == (1...12).map { String(9_000_000 + $0) })
        mark("localShelf")
    }
}

// Record the synchronous actor stages without yielding or waiting on the main thread.
final class LocalLaunchClock: @unchecked Sendable {
    static let shared = LocalLaunchClock()
    private let lock = NSLock()
    private var marks = [String: Double]()
    private var rechecks = 0
    private var rewrites = 0

    var snapshot: [String: Double] { lock.withLock { marks } }
    var rescans: Int { lock.withLock { rechecks } }
    var writes: Int { lock.withLock { rewrites } }

    func write() {
        lock.withLock {
            if marks["scanEnd"] == nil { rewrites += 1 }
        }
    }

    func mark(_ name: String) {
        lock.withLock {
            if marks[name] == nil { marks[name] = CACurrentMediaTime() }
        }
    }

    func rescan() {
        lock.withLock { if marks["scanEnd"] == nil { rechecks += 1 } }
    }
}
#else
#error("Only for the simulator")
#endif
