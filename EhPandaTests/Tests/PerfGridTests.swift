//
//  PerfGridTests.swift
//  EhPandaTests
//

import CoreFoundation
import UIKit
import XCTest
@testable import EhPanda

final class PerfGridTests: XCTestCase {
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
