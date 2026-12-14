import CryptoKit
import Foundation
import Observation

struct ReadingLedger: Codable {
    struct Book: Codable {
        var language: String
        var category: String
        var pages = Set<Int>()
        var finished = false
    }

    struct Day: Codable {
        var seconds: TimeInterval = 0
        var books = [String: Book]()
    }

    var days = [Date: Day]()

    mutating func record(_ gallery: Gallery, pages: Set<Int>, language: Language?, at date: Date, calendar: Calendar) {
        guard !pages.isEmpty else { return }
        let key = Data(SHA256.hash(data: Data(gallery.id.utf8))).base64EncodedString()
        let day = calendar.startOfDay(for: date)
        var book = days[day]?.books[key] ?? Book(
            language: (language ?? gallery.language ?? .other).rawValue, category: gallery.category.rawValue
        )
        book.pages.formUnion(pages)
        if pages.contains(gallery.pageCount) { book.finished = true }
        days[day, default: Day()].books[key] = book
    }

    mutating func addTime(from start: Date, to end: Date, calendar: Calendar) {
        var date = start
        while date < end, let day = calendar.dateInterval(of: .day, for: date) {
            let stop = min(end, day.end)
            days[day.start, default: Day()].seconds += stop.timeIntervalSince(date)
            date = stop
        }
    }

    struct Summary {
        var seconds: TimeInterval = 0
        var pages = 0
        var books = Set<String>()
        var finished = Set<String>()
        var languages = [String: Int]()
        var categories = [String: Int]()
        var longestStreak = 0
    }

    func summary(in range: DateInterval, calendar: Calendar) -> Summary {
        var result = Summary()
        var streak = 0
        var day = range.start
        while day < range.end {
            if let value = days[day] {
                result.seconds += value.seconds
                for (id, book) in value.books {
                    result.pages += book.pages.count
                    if book.finished { result.finished.insert(id) }
                    if result.books.insert(id).inserted {
                        result.languages[book.language, default: 0] += 1
                        result.categories[book.category, default: 0] += 1
                    }
                }
                streak += 1
                result.longestStreak = max(result.longestStreak, streak)
            } else {
                streak = 0
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }
}

@MainActor @Observable
final class ReadingStatistics {
    static let shared = ReadingStatistics()
    private let defaults: UserDefaults
    private let file: URL
    private let writer = DispatchQueue(label: "dev.ehpanda.reading-statistics", qos: .utility)
    private static let preference = "reader.statistics"
    private(set) var ledger = ReadingLedger()
    private(set) var saveFailed = false
    private(set) var revision = 0
    @ObservationIgnored private var active = [UUID: Int]()
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var corrupt = false
    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.preference)
            if !enabled { pause() }
        }
    }

    init(file: URL = URL.applicationSupportDirectory.appending(path: "ReadingStatistics-v1.json"),
         defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.file = file
        enabled = defaults.bool(forKey: Self.preference)
    }

    func load() async {
        guard !loaded else { return }
        let saved: ReadingLedger? = await withCheckedContinuation { continuation in
            writer.async { [file] in
                if FileManager.default.fileExists(atPath: file.path) {
                    continuation.resume(returning: try? JSONDecoder().decode(ReadingLedger.self, from: Data(contentsOf: file)))
                } else {
                    continuation.resume(returning: ReadingLedger())
                }
            }
        }
        guard !loaded else { return }
        loaded = true
        if let saved { ledger = saved } else { corrupt = true; saveFailed = true }
    }

    // Multiple foreground iPad windows share one clock, but each contributes visible pages.
    func begin(_ gallery: Gallery, pages: Set<Int>, language: Language?, session: Int?, at now: Date = .now) -> UUID? {
        guard enabled, loaded, !corrupt, let session, BrowsingSession.canRecord(session),
              gallery.id.isValidGID, !pages.isEmpty else { return nil }
        let token = UUID()
        if active.isEmpty { lastTick = now }
        active[token] = session
        ledger.record(gallery, pages: pages, language: language, at: now, calendar: .current)
        return token
    }

    func tick(_ token: UUID, at now: Date = .now) {
        guard let session = active[token], BrowsingSession.canRecord(session), let start = lastTick else { return }
        // Don't charge time suspended by the OS, or a jump in the system clock.
        if (0...25).contains(now.timeIntervalSince(start)) {
            ledger.addTime(from: start, to: now, calendar: .current)
        }
        lastTick = now
    }

    func end(_ token: UUID, at now: Date = .now) {
        guard active[token] != nil else { return }
        tick(token, at: now)
        active[token] = nil
        if active.isEmpty { lastTick = nil }
        // A page turn ends one sample and immediately starts the next.
        // Coalesce frequent changes instead of serializing the entire history per page.
        guard scheduled == nil else { return }
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.persist()
        }
    }

    func pause() {
        guard !active.isEmpty || scheduled != nil else { return }
        if let token = active.keys.first { tick(token) }
        active.removeAll()
        lastTick = nil
        persist()
    }

    func clear() {
        revision &+= 1
        active.removeAll()
        lastTick = nil
        loaded = true
        corrupt = false
        ledger = ReadingLedger()
        persist()
    }

    func flush() {
        if let token = active.keys.first { tick(token) }
        if scheduled != nil || !active.isEmpty { persist() }
    }

    func persist() {
        guard loaded, !corrupt else { return }
        scheduled?.cancel()
        scheduled = nil
        let snapshot = ledger
        writer.async { [file] in
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtection])
                Task { @MainActor in self.saveFailed = false }
            } catch {
                Task { @MainActor in self.saveFailed = true }
            }
        }
    }
}
