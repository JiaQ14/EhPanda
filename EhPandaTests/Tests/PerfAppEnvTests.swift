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
