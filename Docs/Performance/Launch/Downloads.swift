// Only compiled into the isolated launch harness, never the app or a device build.
#if targetEnvironment(simulator)
private extension LaunchProbe {
    var localCount: Int { large ? 256 : 16 }
    var localPages: Int { large ? 48 : 8 }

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
            for (index, file) in names {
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
            let item = GalleryCacheItem(
                gallery: gallery, detail: detail, folderName: name, pageCount: localPages, createdDate: date,
                directoryIdentifier: UUID(), status: .completed, imageQuality: .standard,
                updatedDate: date, byteCount: Int64(cover.count + localPages - 1), coverFileName: names[1],
                pageFiles: names, pageIdentifiers: names.mapValues { _ in UUID() },
                remoteImageURLs: [:], originalImageURLs: [:]
            )
            try encoder.encode(item).write(to: directory.appendingPathComponent(GalleryCacheItem.manifestFileName))
            guard let fingerprint = GalleryCacheDirectoryFingerprint.capture(at: directory) else {
                fatalError("No fixture fingerprint")
            }
            entries[name] = .init(fingerprint: fingerprint, item: item)
        }
        try GalleryCacheLibraryIndexStore(fileURL: Self.localIndex, maximumByteCount: 64 * 1024 * 1024)
            .save(.init(directories: entries))
        if environment["EH_LEGACY_INDEX"] == "1" {
            // Emulate the old schema independently of the revision that reads it.
            struct Legacy: Encodable {
                let schemaVersion = 1
                let directories: [String: GalleryCacheLibraryIndex.DirectoryEntry]
            }
            let legacy = JSONEncoder()
            legacy.dateEncodingStrategy = .secondsSince1970
            try legacy.encode(Legacy(directories: entries)).write(to: Self.localIndex, options: .atomic)
        }
    }
}

extension LaunchProbe {
    nonisolated static var localDocuments: URL { root.appendingPathComponent("Documents", isDirectory: true) }
    nonisolated static var localIndex: URL { root.appendingPathComponent("GalleryCacheLibraryIndex-v1.json") }

    func localState(_ books: [GalleryCacheItem]) {
        mark("localState")
        localUpdates += 1
        precondition(books.count == localCount && books.first?.id == "9000001")
        precondition(books.last?.id == String(9_000_000 + localCount))
        precondition(books.allSatisfy { $0.status == .completed && $0.pageFiles.count == localPages })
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

    var snapshot: [String: Double] { lock.withLock { marks } }
    var rescans: Int { lock.withLock { rechecks } }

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
