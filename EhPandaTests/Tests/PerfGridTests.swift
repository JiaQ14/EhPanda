//
//  PerfGridTests.swift
//  EhPandaTests
//

import CoreFoundation
import SwiftUI
import UIKit
import XCTest
@testable import EhPanda

final class PerfGridTests: XCTestCase {
    #if !PERF_BASELINE
    @MainActor
    func testGridUpdatesKeepLatestActionsAndSameIDMetadata() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180 { return list }
            return view.subviews.lazy.compactMap { collection($0) }.first
        }
        var settings = Setting()
        settings.listDisplayMode = .waterfall
        let books = (1...80).map {
            Gallery(gid: String($0), token: "", title: "Item \($0)", rating: 4, tags: [],
                    category: .manga, pageCount: 1, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
        }
        var actions = [String]()
        func root(_ items: [Gallery], state: LoadingState, prefix: String) -> GenericList {
            GenericList(galleries: items, setting: settings, pageNumber: nil,
                        loadingState: state, footerLoadingState: .idle,
                        navigateAction: { actions.append(prefix + $0) })
        }
        let host = UIHostingController(rootView: root(books, state: .idle, prefix: "old"))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let list = try XCTUnwrap(collection(host.view))
        let path = IndexPath(item: 0, section: 0)
        for _ in 0..<100 where list.cellForItem(at: path) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let first = try XCTUnwrap(list.cellForItem(at: path))
        let offset = list.contentOffset
        XCTAssertTrue(first.accessibilityActivate())
        host.rootView = root(books, state: .loading, prefix: "new")
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(list.cellForItem(at: path) === first)
        XCTAssertEqual(list.contentOffset, offset)
        XCTAssertTrue(first.accessibilityActivate())
        XCTAssertEqual(actions, ["old1", "new1"])
        var updated = books
        updated[0].title = "Revised"
        updated.insert(books[0], at: 1)
        host.rootView = root(updated, state: .idle, prefix: "updated")
        for _ in 0..<100 where list.cellForItem(at: path)?.accessibilityLabel != "Revised" {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(list.numberOfItems(inSection: 0), books.count)
        XCTAssertEqual(list.cellForItem(at: path)?.accessibilityLabel, "Revised")
    }
    #endif

    @MainActor
    func testUnchangedGridUpdateBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180 { return list }
            return view.subviews.lazy.compactMap { collection($0) }.first
        }
        var setting = Setting()
        setting.listDisplayMode = .covers
        let galleries = (1...2_048).map {
            Gallery(gid: String($0), token: "sample", title: "Page \($0)", rating: 0, tags: [],
                    category: .manga, pageCount: 10, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
        }
        func root(_ state: LoadingState) -> GenericList {
            GenericList(galleries: galleries, setting: setting, pageNumber: nil,
                        loadingState: state, footerLoadingState: .idle)
        }
        let host = UIHostingController(rootView: root(.idle))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let list = try XCTUnwrap(collection(host.view))
        for _ in 0..<100 where list.visibleCells.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(list.numberOfItems(inSection: 0), galleries.count)
        let initialOffset = list.contentOffset
        let path = IndexPath(item: 0, section: 0)
        let first = try XCTUnwrap(list.cellForItem(at: path))
        var durations = [Double]()
        var checksum = 0
        for pass in 0...5 {
            let start = CACurrentMediaTime()
            for step in 0..<16 {
                host.rootView = root(step.isMultiple(of: 2) ? .loading : .idle)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
            let finish = CACurrentMediaTime()
            XCTAssertEqual(list.contentOffset, initialOffset)
            XCTAssertTrue(list.cellForItem(at: path) === first)
            XCTAssertEqual(first.accessibilityLabel, "Page 1")
            if pass > 0 {
                durations.append((finish - start) * 1000)
                checksum += list.numberOfItems(inSection: 0)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        print("EH_PERF Grid pending n=2048 repeats=16 median_ms=\(durations.sorted()[2]) "
              + "samples_ms=\(durations) checksum=\(checksum)")
    }

    @MainActor
    func testBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let grid = PerfGridFixture(galleries: 12_000)
        let layout = grid.layout
        XCTAssertNotNil(layout.layoutAttributesForItem(at: IndexPath(item: 12_000, section: 0)))
        let rects = (0..<4_096).map { index in
            // Short scrolls interspersed with jumps across the grid.
            let y = (index / 64) * 7_000 + (index % 64) * 32
            return CGRect(x: 0, y: CGFloat(y), width: 712, height: 920)
        }
        benchmark("visible", iterations: rects.count) {
            var checksum = 0
            for rect in rects {
                let items = layout.layoutAttributesForElements(in: rect) ?? []
                checksum += items.count * 31
                checksum += (items.first?.indexPath.item ?? -1) * 7
                checksum += items.last?.indexPath.item ?? -1
            }
            return checksum
        }

        let updates = 128
        benchmark("footer", iterations: updates) {
            var checksum = 0
            for step in 0..<updates {
                let height: CGFloat = step.isMultiple(of: 2) ? 80 : 50
                guard layout.updateMeasuredHeights([.footer: height]) else { return -1 }
                layout.prepare()
                checksum += Int(layout.collectionViewContentSize.height)
            }
            return checksum
        }
        withExtendedLifetime(grid) {}
    }

    private func benchmark(_ name: String, iterations: Int, run: () -> Int) {
        let checksum = autoreleasepool(invoking: run)
        XCTAssertGreaterThan(checksum, 0)
        var samples = [Double]()
        for _ in 0..<7 {
            autoreleasepool {
                let start = CFAbsoluteTimeGetCurrent()
                let value = run()
                samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
                XCTAssertEqual(value, checksum)
            }
        }
        let median = samples.sorted()[samples.count / 2]
        print("EH_PERF Grid \(name) galleries=12000 iterations=\(iterations) samples=\(samples.count) "
              + "median_ms=\(median) checksum=\(checksum)")
    }

    @MainActor
    func testHeightProviderIsScopedToSnapshotAndWidth() throws {
        let grid = PerfGridFixture(galleries: 0)
        var measurements = [CGFloat]()
        func load(extra: CGFloat) {
            grid.load(galleries: 15, provider: { _, width in
                measurements.append(width)
                return extra + width
            })
        }
        let first = IndexPath(item: 0, section: 0)
        load(extra: 100)
        let initial = try XCTUnwrap(grid.layout.layoutAttributesForItem(at: first)?.frame)
        let calls = measurements.count
        XCTAssertGreaterThanOrEqual(calls, 15)
        grid.layout.contentHeaderHeight = 44
        grid.layout.prepare()
        let shifted = try XCTUnwrap(grid.layout.layoutAttributesForItem(at: first)?.frame)
        XCTAssertEqual(shifted, initial.offsetBy(dx: 0, dy: 44))
        #if !PERF_BASELINE
        XCTAssertEqual(measurements.count, calls)
        #endif
        load(extra: 150)
        let replaced = try XCTUnwrap(grid.layout.layoutAttributesForItem(at: first)?.frame)
        XCTAssertEqual(replaced.height, initial.height + 50, accuracy: 0.01)
        measurements.removeAll()
        grid.collectionView.bounds.size.width = 390
        grid.layout.invalidateLayout()
        grid.collectionView.layoutIfNeeded()
        let resized = try XCTUnwrap(grid.layout.layoutAttributesForItem(at: first)?.frame)
        XCTAssertNotEqual(resized.width, initial.width)
        XCTAssertEqual(measurements.last, resized.width)
        XCTAssertEqual(resized.height, resized.width / Defaults.ImageSize.rowAspect + 150 + resized.width, accuracy: 0.01)
        measurements.removeAll()
        grid.layout.invalidateEstimatedHeights(for: [.gallery("3")])
        grid.layout.prepare()
        XCTAssertFalse(measurements.isEmpty)
        #if !PERF_BASELINE
        XCTAssertEqual(measurements.count, 1)
        measurements.removeAll()
        let category = grid.collectionView.traitCollection.preferredContentSizeCategory
        grid.collectionView.traitOverrides.preferredContentSizeCategory = category == .small ? .extraLarge : .small
        grid.collectionView.updateTraitsIfNeeded()
        grid.layout.prepare()
        XCTAssertGreaterThanOrEqual(measurements.count, 15)
        #endif
        grid.assertQuery(CGRect(x: 0, y: 450, width: 390, height: 1_600))
    }

    @MainActor
    func testSameBucketsRefilterBothAxesAndRefreshAfterAnItemMovesIn() throws {
        let grid = PerfGridFixture(galleries: 120)
        for rect in [
            CGRect(x: 0, y: 10, width: 100, height: 90),
            CGRect(x: 590, y: 10, width: 100, height: 90),
            CGRect(x: 590, y: 220, width: 100, height: 90),
            CGRect(x: 0, y: 511.5, width: 712, height: 2)
        ] {
            grid.assertQuery(rect)
        }

        let rect = CGRect(x: 0, y: 1_070, width: 712, height: 300)
        grid.assertQuery(rect)
        let first = IndexPath(item: 0, section: 0)
        let original = try XCTUnwrap(grid.layout.layoutAttributesForItem(at: first)?.frame)
        XCTAssertFalse(original.intersects(rect))
        grid.measure([.gallery("0"): 1_700])
        grid.assertQuery(rect)
        XCTAssertTrue(grid.layout.layoutAttributesForElements(in: rect)?.contains { $0.indexPath == first } == true)
        grid.assertQuery(CGRect(x: 0, y: -60, width: 712, height: 2_100))
        grid.measure([.gallery("0"): original.height])
        grid.assertQuery(rect)
    }

    @MainActor
    func testLocalRelayoutAndFooterGrowthPreserveUnchangedFrames() throws {
        let grid = PerfGridFixture(galleries: 100)
        let layout = grid.layout
        let first = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame)
        let next = IndexPath(item: 5, section: 0)
        let suffix = IndexPath(item: 80, section: 0)
        let original = try XCTUnwrap(layout.layoutAttributesForItem(at: suffix)?.frame)
        let height = layout.collectionViewContentSize.height
        grid.measure([.gallery("0"): first.height + 60, .gallery("5"): first.height - 60])
        XCTAssertEqual(layout.layoutAttributesForItem(at: next)?.frame.minY, first.maxY + 12 + 60)
        XCTAssertEqual(layout.layoutAttributesForItem(at: suffix)?.frame, original)
        XCTAssertEqual(layout.collectionViewContentSize.height, height)
        grid.assertQuery(CGRect(x: 0, y: 190, width: 712, height: 640))

        let belowFooter = CGRect(x: 0, y: height + 650, width: 712, height: 100)
        grid.assertQuery(belowFooter)
        grid.measure([.footer: 1_150])
        XCTAssertEqual(layout.collectionViewContentSize.height, height + 1_100)
        grid.assertQuery(belowFooter)
        grid.measure([.footer: 50])
        XCTAssertEqual(layout.collectionViewContentSize.height, height)
        grid.assertQuery(belowFooter)
    }

    @MainActor
    func testQueriesAfterTruncationAppendAndWidthChange() {
        let grid = PerfGridFixture(galleries: 320)
        let rect = CGRect(x: 0, y: 3_500, width: 712, height: 1_100)
        for count in [15, 160, 0, 320] {
            grid.assertQuery(rect)
            grid.load(galleries: count)
            grid.assertQuery(rect)
            grid.assertQuery(CGRect(x: 0, y: -10, width: 712, height: 18_000))
        }
        grid.assertQuery(rect)
        let previousWidth = grid.layout.currentItemWidth
        grid.collectionView.bounds.size.width = 390
        grid.layout.invalidateLayout()
        grid.collectionView.layoutIfNeeded()
        XCTAssertFalse(grid.layout.acceptsMeasuredWidth(previousWidth, for: .gallery("0")))
        grid.assertQuery(rect)
    }
}

@MainActor
final class PerfGridFixture: NSObject, UICollectionViewDataSource {
    let layout = WaterfallCollectionLayout()
    let collectionView: UICollectionView
    private var itemCount = 0

    init(galleries: Int) {
        collectionView = UICollectionView(
            frame: CGRect(x: 0, y: 0, width: 712, height: 920),
            collectionViewLayout: layout
        )
        super.init()
        layout.columnOffset = 2
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "grid")
        collectionView.dataSource = self
        load(galleries: galleries)
    }

    func load(galleries: Int, provider: ((WaterfallItemID, CGFloat) -> CGFloat)? = nil) {
        var ids = (0..<galleries).map { WaterfallItemID.gallery(String($0)) }
        if !ids.isEmpty { ids.append(.footer) }
        itemCount = ids.count
        layout.setItems(ids, estimatedGalleryExtraHeight: 0,
                        estimatedGalleryExtraHeightProvider: provider, estimatedFooterHeight: 50)
        collectionView.reloadData()
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
    }

    func measure(_ heights: [WaterfallItemID: CGFloat]) {
        XCTAssertTrue(layout.updateMeasuredHeights(heights))
        layout.prepare()
    }

    func assertQuery(_ rect: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        let expected = (0..<itemCount).compactMap { index -> IndexPath? in
            let path = IndexPath(item: index, section: 0)
            guard let frame = layout.layoutAttributesForItem(at: path)?.frame else {
                XCTFail("Missing item \(index)", file: file, line: line)
                return nil
            }
            return frame.intersects(rect) ? path : nil
        }
        let actual = layout.layoutAttributesForElements(in: rect) ?? []
        XCTAssertEqual(actual.map(\.indexPath), expected, "Query \(rect)", file: file, line: line)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        itemCount
    }

    func collectionView(
        _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        collectionView.dequeueReusableCell(withReuseIdentifier: "grid", for: indexPath)
    }
}
