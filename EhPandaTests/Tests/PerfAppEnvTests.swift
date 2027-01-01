import CoreData
import CoreFoundation
import XCTest
@testable import EhPanda

final class PerfAppEnvTests: XCTestCase {
    private func fixture(_ count: Int) throws -> AppEnvMO {
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let entity = try XCTUnwrap(model.entitiesByName["AppEnvMO"])
        let row = AppEnvMO(entity: entity, insertInto: nil)
        var translator = TagTranslator()
        for index in 0..<count {
            let key = "sample \(index)"
            translator.translations["artist" + key] = .init(namespace: .artist, key: key, value: "sample **\(index)**")
        }
        row.tagTranslator = try XCTUnwrap(translator.toData())
        row.historyKeywords = try XCTUnwrap((0..<40).map { "query \($0)" }.toData())
        row.quickSearchWords = try XCTUnwrap((0..<10).map { QuickSearchWord(name: "Item", content: "\($0)") }.toData())
        var filter = Filter()
        filter.minimumRating = 3
        row.searchFilter = try XCTUnwrap(filter.toData())
        return row
    }

    #if !PERF_BASELINE
    @MainActor func testQuickSearchChangesMergeAcrossStaleSheets() throws {
        let row = try fixture(0)
        let original = row.searchPreferences().quickSearchWords
        let new = QuickSearchWord(name: "New", content: "Test")
        var renamed = original[1]
        renamed.name = "Changed"
        var revised = original[1]
        revised.content = "Revised"
        XCTAssertTrue(row.applyQuickSearchChange(.append(new)))
        XCTAssertFalse(row.applyQuickSearchChange(.append(new)))
        XCTAssertTrue(row.applyQuickSearchChange(.edit(before: original[1], after: renamed)))
        XCTAssertTrue(row.applyQuickSearchChange(.edit(before: original[1], after: revised)))
        XCTAssertTrue(row.applyQuickSearchChange(.remove([original[0].id])))
        var removed = original[0]
        removed.name = "Stale edit"
        XCTAssertFalse(row.applyQuickSearchChange(.edit(before: original[0], after: removed)))
        XCTAssertFalse(row.applyQuickSearchChange(.move([new.id], before: original[0].id)))
        XCTAssertTrue(row.applyQuickSearchChange(.move([original[3].id], before: original[1].id)))
        let merged = row.searchPreferences().quickSearchWords
        revised.name = renamed.name
        XCTAssertEqual(merged, [original[3], revised, original[2]] + Array(original.dropFirst(4)) + [new])
        let unchanged = row.quickSearchWords
        XCTAssertFalse(row.applyQuickSearchChange(.remove([original[0].id])))
        XCTAssertEqual(row.quickSearchWords, unchanged)
        row.quickSearchWords = Data([0xff])
        XCTAssertFalse(row.applyQuickSearchChange(.append(new)))
        XCTAssertEqual(row.quickSearchWords, Data([0xff]))
        row.quickSearchWords = nil
        XCTAssertTrue(row.applyQuickSearchChange(.append(new)))
        XCTAssertEqual(row.searchPreferences().quickSearchWords, [new])
    }

    @MainActor func testPreparedTranslatorIsOneShotAndUsesCurrentSettings() async throws {
        let row = try fixture(2_048)
        let preparation = LaunchTagPreparation()
        preparation.start(row.tagTranslator)
        var changed = Setting()
        changed.autoLockPolicy = .instantly
        changed.detectsLinksFromClipboard = false
        row.setting = try XCTUnwrap(changed.toData())
        row.historyKeywords = ["updated"].toData()
        let result = await preparation.take()
        let snapshot = try XCTUnwrap(result)
        let current = row.toEntity(prepared: snapshot)
        XCTAssertEqual(current, row.toEntity())
        XCTAssertEqual(current.tagTranslator.translations.count, 2_048)
        XCTAssertEqual(current.setting.autoLockPolicy, .instantly)
        XCTAssertEqual(current.historyKeywords, ["updated"])
        let second = await preparation.take()
        XCTAssertNil(second)
    }

    @MainActor func testSameRevisionReplacementCorruptAndEmptyTranslator() async throws {
        let row = try fixture(2_048)
        let preparation = LaunchTagPreparation()
        preparation.start(row.tagTranslator)
        var imported = row.toEntity().tagTranslator
        imported.translations["artistsample 1"] = .init(namespace: .artist, key: "sample 1", value: "corrected")
        row.tagTranslator = try XCTUnwrap(imported.toData())
        let first = await preparation.take()
        let old = try XCTUnwrap(first)
        XCTAssertEqual(old.translator.renderRevision, imported.renderRevision)
        XCTAssertNotEqual(old.translator, imported)
        XCTAssertEqual(row.toEntity(prepared: old), row.toEntity())
        XCTAssertEqual(row.toEntity(prepared: old).tagTranslator, imported)
        row.tagTranslator = Data(repeating: 255, count: 70_000)
        preparation.start(row.tagTranslator)
        let bad = await preparation.take()
        XCTAssertNotNil(bad)
        XCTAssertEqual(row.toEntity(prepared: bad), row.toEntity())
        XCTAssertEqual(row.toEntity(prepared: old).tagTranslator, TagTranslator())
        row.tagTranslator = nil
        XCTAssertEqual(row.toEntity(prepared: old), row.toEntity())
        for data in [nil, TagTranslator().toData()] {
            preparation.start(old.data)
            preparation.start(data)
            let skipped = await preparation.take()
            XCTAssertNil(skipped)
        }
    }

    @MainActor func testSearchFieldsRemainIndependent() async throws {
        let row = try fixture(100)
        func check() {
            let full = row.toEntity()
            let fields = row.searchPreferences()
            XCTAssertEqual(fields.searchFilter, full.searchFilter)
            XCTAssertEqual(fields.quickSearchWords, full.quickSearchWords)
            XCTAssertEqual(fields.historyKeywords, full.historyKeywords)
        }
        check()
        row.tagTranslator = Data([0xff])
        row.historyKeywords = nil
        check()
        row.historyKeywords = ["new"].toData()
        row.quickSearchWords = Data([0xff])
        row.searchFilter = nil
        check()
        XCTAssertEqual(row.searchPreferences().historyKeywords, ["new"])
    }
    #endif

    @MainActor func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        for count in [0, 16_384] {
            let row = try fixture(count)
            var samples = [Double]()
            for round in 0...9 {
                let start = CFAbsoluteTimeGetCurrent()
                #if PERF_BASELINE
                let fields = row.toEntity()
                #else
                let fields = row.searchPreferences()
                #endif
                let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
                XCTAssertEqual(fields.searchFilter.minimumRating, 3)
                XCTAssertEqual(fields.historyKeywords, (0..<40).map { "query \($0)" })
                XCTAssertEqual(fields.quickSearchWords.map(\.content), (0..<10).map(String.init))
                if round > 0 { samples.append(ms) }
            }
            print("EH_PERF AppEnv tags=\(count) median_ms=\(samples.sorted()[4]) samples_ms=\(samples)")
        }
    }
}
