import XCTest
import SwiftUI
import ComposableArchitecture
@testable import EhPanda

final class PerfShelfTests: XCTestCase {
    private func makeBooks(_ count: Int) throws -> [GalleryCacheItem] {
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let prefix = "PerfShelf-" + UUID().uuidString
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12))
            .image { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 12)) }.pngData())
        let file = "1.png"
        var created = [URL]()
        defer {
            let folders = created
            addTeardownBlock { for folder in folders { try FileManager.default.removeItem(at: folder) } }
        }
        return try (1...count).map { index in
            let name = "\(prefix)-\(index)"
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            created.append(folder)
            try png.write(to: folder.appendingPathComponent(file))
            let id = String(9100000 + index)
            let date = Date(timeIntervalSince1970: TimeInterval(index))
            let gallery = Gallery(gid: id, token: "sample", title: "Volume \(index)", rating: 4,
                                  tags: [], category: .manga, pageCount: 1, postedDate: date,
                                  coverURL: nil, galleryURL: nil)
            let detail = GalleryDetail(
                gid: id, title: gallery.title, jpnTitle: nil, isFavorited: false, visibility: .yes,
                rating: 4, userRating: 0, ratingCount: 0, category: .manga, language: .japanese,
                uploader: "", postedDate: date, coverURL: nil, favoritedCount: 0, pageCount: 1,
                sizeCount: 1, sizeType: "MB", torrentCount: 0
            )
            return GalleryCacheItem(
                gallery: gallery, detail: detail, folderName: name, pageCount: 1, createdDate: date,
                status: .completed, imageQuality: .standard, updatedDate: date, byteCount: Int64(png.count),
                coverFileName: file, pageFiles: [1: file], remoteImageURLs: [:], originalImageURLs: [:]
            )
        }
    }

    #if !PERF_BASELINE
    @MainActor func testCoverRemovalAndLinkAreRevalidated() throws {
        let books = try makeBooks(2)
        let fallback = try XCTUnwrap(URL(string: "https://example.invalid/fallback"))
        let item = books[0]
        let path = try XCTUnwrap(item.coverFileURL)
        let card = GalleryListPresentation(coverURL: fallback, status: nil, localCover: item.coverFile)
        XCTAssertEqual(card.coverURL, path)
        var revised = item
        revised.updatedDate = item.updatedDate.addingTimeInterval(1)
        XCTAssertNotEqual(card, GalleryListPresentation(coverURL: fallback, status: nil, localCover: revised.coverFile))
        try FileManager.default.removeItem(at: path)
        XCTAssertEqual(card.coverURL, fallback)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: XCTUnwrap(books[1].coverFileURL))
        XCTAssertEqual(card.coverURL, fallback)
        revised.coverFileName = "../1.png"
        XCTAssertNil(revised.coverFile?.url)
    }

    @MainActor func testDetailRowsAreLazyAndKeepPagination() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180 { return list }
            for child in view.subviews {
                if let list = collection(in: child) { return list }
            }
            return nil
        }
        var setting = Setting()
        setting.listDisplayMode = .detail
        let galleries = (1...500).map {
            Gallery(gid: String($0), token: "fixture", title: "Item", rating: 4, tags: [],
                    category: .manga, pageCount: 1, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
        }
        let next = PageNumber(maximum: 1)
        let cases: [(Int, PageNumber?, LoadingState, Int, Int)] = [
            (500, nil, .idle, 500, 0), (1, next, .idle, 1, 1), (1, next, .loading, 2, 0),
            (1, next, .failed(.parseFailed), 2, 0), (1, PageNumber(), .loading, 1, 0)
        ]
        for (count, page, footer, expected, calls) in cases {
            var requested = Set<String>()
            var fetches = 0
            let host = UIHostingController(rootView: GenericList(
                galleries: Array(galleries.prefix(count)), setting: setting,
                actionsProvider: { requested.insert($0); return [] },
                pageNumber: page, loadingState: .idle, footerLoadingState: footer,
                fetchMoreAction: { fetches += 1 }
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            for _ in 0..<100 where requested.isEmpty || fetches < calls {
                try await Task.sleep(for: .milliseconds(10))
            }
            let list = try XCTUnwrap(collection(in: host.view))
            XCTAssertEqual((0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }, expected)
            XCTAssertEqual(fetches, calls)
            XCTAssertTrue(requested.contains("1"))
            if count == 500 { XCTAssertLessThan(requested.count, 100) }
            window.rootViewController = nil
        }
    }
    #endif

    @MainActor func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let books = try makeBooks(500)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            defaults.removePersistentDomain(forName: suite)
        }
        func grid(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180, !list.visibleCells.isEmpty {
                return list
            }
            for child in view.subviews {
                if let list = grid(in: child) { return list }
            }
            return nil
        }
        for mode in [ListDisplayMode.covers, .waterfall, .detail] {
            var setting = Setting()
            setting.listDisplayMode = mode
            var samples = [Double]()
            for pass in 0...5 {
                var state = CacheReducer.State()
                state.items = books
                let store = Store(initialState: state) {
                    Reduce<CacheReducer.State, CacheReducer.Action> { _, _ in .none }
                }
                let started = CACurrentMediaTime()
                let host = UIHostingController(rootView: CacheView(
                    store: store, user: .init(), setting: .constant(setting),
                    blurRadius: 0, tagTranslator: .init()
                ).defaultAppStorage(defaults))
                window.rootViewController = host
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                while grid(in: host.view) == nil && CACurrentMediaTime() - started < 8 {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let elapsed = (CACurrentMediaTime() - started) * 1_000
                let list = try XCTUnwrap(grid(in: host.view))
                let count = (0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
                XCTAssertEqual(count, books.count)
                XCTAssertTrue(list.indexPathsForVisibleItems.contains { $0.item == 0 })
                if pass > 0 { samples.append(elapsed) }
                window.rootViewController = nil
                try await Task.sleep(for: .milliseconds(100))
            }
            print("EH_PERF Shelf mode=\(mode) n=\(books.count) median_ms=\(samples.sorted()[2]) samples_ms=\(samples)")
        }
    }
}
