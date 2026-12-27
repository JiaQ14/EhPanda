// Appended only to the generated simulator copy of EhPandaApp.swift.
#if targetEnvironment(simulator)
import CoreData

@MainActor final class LaunchProbe: NSObject {
    static let shared = LaunchProbe()
    private let epoch: Double
    private var marks = [String: Double]()
    private var link: CADisplayLink?
    private var last: Double?
    private var gap = 0.0
    private var samples = 0
    private let environment = ProcessInfo.processInfo.environment
    private var large: Bool { environment["EH_PROFILE"] == "large" }
    private var count: Int { large ? 16_384 : 64 }
    private var pages: Int { large ? 4_096 : 48 }
    private var words: Int { large ? 16_384 : 0 }
    private nonisolated static var root: URL {
        FileUtil.url(for: .applicationSupportDirectory)!
            .appendingPathComponent("Launch-" + ProcessInfo.processInfo.environment["EH_CASE"]!, isDirectory: true)
    }
    nonisolated static var metadata: URL { root.appendingPathComponent("ReadingMetadata-v1.json") }
    nonisolated static var database: URL { root.appendingPathComponent("Model.sqlite") }

    override init() {
        let first = CACurrentMediaTime()
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        precondition(sysctl(&mib, 4, &info, &size, nil, 0) == 0)
        let time = info.kp_proc.p_un.__p_starttime
        epoch = CACurrentMediaTime() - (Date().timeIntervalSince1970
            - Double(time.tv_sec) - Double(time.tv_usec) / 1_000_000)
        super.init()
        marks["app"] = first - epoch
    }

    func begin() {
        precondition(["small", "large"].contains(environment["EH_PROFILE"]))
        precondition(UUID(uuidString: environment["EH_CASE"] ?? "") != nil)
        precondition(!AppUtil.isTesting && !CookieUtil.didLogin)
        UserDefaults.standard.register(defaults: [
            "home.modules.v1": "resume,-downloads,-pinned,-popular,-frontpage,-toplists"
        ])
        if environment["EH_SEED"] == "1" {
            do { try seed() } catch { fatalError("Fixture creation failed: \(error)") }
            print("EH_SEED count=\(count) pages=\(pages) words=\(words)")
            fflush(stdout)
            exit(0)
        }
        precondition(FileManager.default.fileExists(atPath: Self.database.path))
        mark("delegate")
        let display = CADisplayLink(target: self, selector: #selector(frame))
        display.add(to: .main, forMode: .common)
        link = display
    }

    func mark(_ label: String) {
        if marks[label] == nil { marks[label] = CACurrentMediaTime() - epoch }
    }

    func home(_ ids: [String]) {
        precondition(ids == (1...12).map { String(8_000_000 + $0) })
        precondition(ReadingLibrary.shared.ready && !ReadingLibrary.shared.saveFailed)
        precondition(ReadingLibrary.shared.records.count == pages)
        precondition(ReadingLibrary.shared.record(ids[0]).page == 2)
        mark("shelf")
    }

    func settings(_ translator: TagTranslator) {
        precondition(translator.translations.count == words)
        mark("settings")
    }

    @objc private func frame() {
        let now = CACurrentMediaTime() - epoch
        if let last, now - last > gap {
            gap = now - last
            marks["gapStart"] = last
            marks["gapEnd"] = now
        }
        last = now
        mark("firstTick")
        if now > 12 {
            print("EH_FAILED timeout \(marks)")
            fflush(stdout)
            exit(1)
        }
        if marks["shelf"] != nil && marks["settings"] != nil && marks["scene"] != nil {
            samples += 1
            if samples == 2 { mark("frame") }
        }
        guard let shown = marks["frame"], let cleanup = marks["clean"], now > max(shown, cleanup) + 0.25 else { return }
        link?.invalidate()
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        var values = marks.mapValues { ($0 * 1_000_000).rounded() / 1_000 }
        values["peakMiB"] = Double(usage.ru_maxrss) / 1_048_576
        values["maxGap"] = gap * 1000
        guard let json = try? JSONSerialization.data(withJSONObject: values, options: .sortedKeys) else { exit(2) }
        print("EH_LAUNCH " + String(decoding: json, as: UTF8.self))
        fflush(stdout)
        exit(0)
    }

    private func seed() throws {
        precondition(!FileManager.default.fileExists(atPath: Self.root.path))
        try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let model = try NSManagedObjectModel.managedObjectModel(
            forResource: CoreDataMigrationVersion.current().rawValue
        )
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: Self.database
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        var translator = TagTranslator(hasCustomTranslations: true)
        for index in 0..<words {
            let key = "sample \(index)"
            translator.translations["artist" + key] = .init(namespace: .artist, key: key, value: "sample **\(index)**")
        }
        var settings = Setting()
        settings.enablesTagsExtension = large
        settings.cacheResumesAutomatically = false
        let env = AppEnvMO(context: context)
        env.setting = try JSONEncoder().encode(settings)
        env.tagTranslator = try JSONEncoder().encode(translator)
        let tags = GalleryTag(rawNamespace: "artist", contents: (0..<10).map {
            .init(rawNamespace: "artist", text: "sample \($0)", isVotedUp: false, isVotedDown: false,
                  textColor: nil, backgroundColor: nil)
        })
        let data = try JSONEncoder().encode([tags])
        var records = [String: ReadingRecord.Metadata]()
        for index in 1...count {
            let id = String(8_000_000 + index)
            let date = Date(timeIntervalSinceReferenceDate: 700_000_000 - Double(index))
            let row = GalleryMO(context: context)
            row.gid = id
            row.category = Category.manga.rawValue
            row.title = "Sample \(index)"
            row.pageCount = 120
            row.tags = data
            row.lastOpenDate = date
            row.postedDate = date
            row.coverURL = nil
            row.galleryURL = nil
            if index <= pages {
                let position = GalleryStateMO(context: context)
                position.gid = id
                position.readingProgress = Int64(index % 100 + 1)
                records[id] = .init(lastRead: date, bookmarks: [1, 3])
            }
            if index.isMultiple(of: 512) {
                try context.save()
                context.reset()
            }
        }
        if context.hasChanges { try context.save() }
        context.reset()
        try coordinator.remove(store)
        try JSONEncoder().encode(records).write(to: Self.metadata, options: .atomic)
    }
}
#else
#error("The launch harness must never be built for a device")
#endif
