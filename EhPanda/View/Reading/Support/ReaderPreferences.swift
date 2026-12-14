import SwiftUI

enum ReaderCrop: String, Codable {
    case off, light, standard
}

enum ReaderBackdrop: String, Codable, CaseIterable {
    case black, gray, ivory, white

    var color: UIColor {
        switch self {
        case .black: .black
        case .gray: .darkGray
        case .ivory: UIColor(red: 0.96, green: 0.93, blue: 0.85, alpha: 1)
        case .white: .white
        }
    }
}

struct ReaderOverrides: Codable, Equatable {
    var readingDirection: ReadingDirection?
    var prefetchLimit: Int?
    var enablesLandscape: Bool?
    var enablesDualPageMode: Bool?
    var exceptCover: Bool?
    var avoidsStatusBarInVerticalMode: Bool?
    var contentDividerHeight: Double?
    var maximumScaleFactor: Double?
    var doubleTapScaleFactor: Double?
    var readerCrop: ReaderCrop?
    var readerPaper: ReaderBackdrop?
    var readerAwake: Bool?
    var readerSmart: Bool?
    var readerSingleBack: Bool?
    var readerShift: Bool?
    var readerMode: ReaderTextMode?
    var readerTarget: String?
    var readerSwipe: Bool?

    init(_ local: Setting, relativeTo global: Setting) {
        if local.readingDirection != global.readingDirection { readingDirection = local.readingDirection }
        if local.prefetchLimit != global.prefetchLimit { prefetchLimit = local.prefetchLimit }
        if local.enablesLandscape != global.enablesLandscape { enablesLandscape = local.enablesLandscape }
        if local.enablesDualPageMode != global.enablesDualPageMode { enablesDualPageMode = local.enablesDualPageMode }
        if local.exceptCover != global.exceptCover { exceptCover = local.exceptCover }
        if local.avoidsStatusBarInVerticalMode != global.avoidsStatusBarInVerticalMode { avoidsStatusBarInVerticalMode = local.avoidsStatusBarInVerticalMode }
        if local.contentDividerHeight != global.contentDividerHeight { contentDividerHeight = local.contentDividerHeight }
        if local.maximumScaleFactor != global.maximumScaleFactor { maximumScaleFactor = local.maximumScaleFactor }
        if local.doubleTapScaleFactor != global.doubleTapScaleFactor { doubleTapScaleFactor = local.doubleTapScaleFactor }
        if local.readerCrop != global.readerCrop { readerCrop = local.readerCrop }
        if local.readerPaper != global.readerPaper { readerPaper = local.readerPaper }
        if local.readerAwake != global.readerAwake { readerAwake = local.readerAwake }
        if local.readerSmart != global.readerSmart { readerSmart = local.readerSmart }
        if local.readerSingleBack != global.readerSingleBack { readerSingleBack = local.readerSingleBack }
        if local.readerShift != global.readerShift { readerShift = local.readerShift }
        if local.readerMode != global.readerMode { readerMode = local.readerMode }
        if local.readerTarget != global.readerTarget { readerTarget = local.readerTarget }
        if local.readerSwipe != global.readerSwipe { readerSwipe = local.readerSwipe }
    }

    func applying(to global: Setting) -> Setting {
        var result = global
        if let readingDirection { result.readingDirection = readingDirection }
        if let prefetchLimit { result.prefetchLimit = prefetchLimit }
        if let enablesLandscape { result.enablesLandscape = enablesLandscape }
        if let enablesDualPageMode { result.enablesDualPageMode = enablesDualPageMode }
        if let exceptCover { result.exceptCover = exceptCover }
        if let avoidsStatusBarInVerticalMode { result.avoidsStatusBarInVerticalMode = avoidsStatusBarInVerticalMode }
        if let contentDividerHeight { result.contentDividerHeight = contentDividerHeight }
        if let maximumScaleFactor { result.maximumScaleFactor = maximumScaleFactor }
        if let doubleTapScaleFactor { result.doubleTapScaleFactor = doubleTapScaleFactor }
        if let readerCrop { result.readerCrop = readerCrop }
        if let readerPaper { result.readerPaper = readerPaper }
        if let readerAwake { result.readerAwake = readerAwake }
        if let readerSmart { result.readerSmart = readerSmart }
        if let readerSingleBack { result.readerSingleBack = readerSingleBack }
        if let readerShift { result.readerShift = readerShift }
        if let readerMode { result.readerMode = readerMode }
        if let readerTarget { result.readerTarget = readerTarget }
        if let readerSwipe { result.readerSwipe = readerSwipe }
        return result
    }

    var data: Data? {
        guard let data = try? JSONEncoder().encode(self), data.count > 2 else { return nil }
        return data
    }
}

final class ReaderPreferenceCache: ObservableObject {
    private var last: Data?
    private var preferences: ReaderOverrides?

    func decode(_ data: Data?) -> ReaderOverrides? {
        guard data != last else { return preferences }
        last = data
        preferences = data.flatMap { try? JSONDecoder().decode(ReaderOverrides.self, from: $0) }
        return preferences
    }
}

@MainActor enum ReaderWake {
    private static var sessions = Set<UUID>()
    private static var previous = false

    static func set(_ id: UUID, active: Bool) {
        if active {
            if sessions.isEmpty { previous = UIApplication.shared.isIdleTimerDisabled }
            sessions.insert(id)
            UIApplication.shared.isIdleTimerDisabled = true
        } else if sessions.remove(id) != nil && sessions.isEmpty {
            UIApplication.shared.isIdleTimerDisabled = previous
        }
    }
}

struct ReaderSpreads {
    let starts: [Int]
    let count: Int

    init(count: Int, dual: Bool, cover: Bool, back: Bool, shift: Bool, wide: Set<Int>) {
        self.count = count
        var result = [Int]()
        var page = 1
        while page <= count {
            result.append(page)
            let single = !dual || (cover && page == 1) || (shift && page == (cover ? 2 : 1))
                || (back && page + 1 == count) || wide.contains(page) || wide.contains(page + 1)
            page += single ? 1 : 2
        }
        starts = result
    }

    func index(_ page: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= page { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    func completionPage(at page: Int, loaded: Set<Int>) -> Int? {
        guard let first = starts.last, (first...count).contains(page),
              loaded.isSuperset(of: first...count) else { return nil }
        return count
    }

    func last(_ first: Int) -> Int {
        let next = index(first) + 1
        return next < starts.count ? starts[next] - 1 : count
    }
}

struct ReaderCommands {
    var jump: () -> Void = {}
    var bookmark: () -> Void = {}
    var showOriginal: Binding<Bool> = .constant(false)
}

extension EnvironmentValues {
    @Entry var readerCommands = ReaderCommands()
    @Entry var readerQueue: [ReaderEntry] = []
}

struct ReaderEntry: Hashable {
    let id: String
    var page: Int?
}

struct ReaderDestination: Identifiable {
    var id: String { entry.id }
    let entry: ReaderEntry
    let gallery: Gallery
    let local: GalleryCacheItem?
}

struct ReaderNeighbors {
    static func groupQueue(_ id: String, books: [GalleryCacheItem], groups: DownloadGroupLibrary,
                           sort: LibrarySort, records: [String: ReadingRecord], japanese: Bool) -> [ReaderEntry] {
        let members = books.filter { groups.assignments[$0.id] == groups.assignments[id] }
        return LibraryFilter().select(members, sortedBy: sort, records: records, displaysJapaneseTitle: japanese)
            .map { ReaderEntry(id: $0.id) }
    }

    var previous: ReaderDestination?
    var next: ReaderDestination?

    static func resolve(_ current: ReaderEntry, queue: [ReaderEntry],
                        items: [GalleryCacheItem], bookmarks: [String: Gallery]) -> Self {
        guard let index = queue.firstIndex(of: current) else { return .init() }
        let local = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func destination(_ entry: ReaderEntry) -> ReaderDestination? {
            let book = local[entry.id]
            guard let gallery = book?.gallery ?? bookmarks[entry.id] else { return nil }
            return .init(entry: entry, gallery: gallery, local: book)
        }
        return .init(previous: queue[..<index].reversed().lazy.compactMap(destination).first,
                     next: queue.dropFirst(index + 1).lazy.compactMap(destination).first)
    }
}
