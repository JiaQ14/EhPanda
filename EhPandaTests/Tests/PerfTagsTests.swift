//
//  PerfTagsTests.swift
//  EhPandaTests
//

import CoreFoundation
import Foundation
import XCTest
@testable import EhPanda

final class PerfTagsTests: XCTestCase {
    private static func translations(count: Int) -> [String: TagTranslation] {
        let namespaces: [TagNamespace] = [.artist, .group, .parody, .character]
        let names = ["blue sky", "paper moon", "sunrise", "night sky"]
        let values = ["蓝天", "月光 **夜**", "日の出", "星空"]
        var result = [String: TagTranslation](minimumCapacity: count)
        for index in 0..<count {
            let namespace = namespaces[index % namespaces.count]
            let kind = (index / namespaces.count) % names.count
            let key = "\(names[kind]) \(index)"
            let value = "\(values[kind]) \(index)"
            result[namespace.rawValue + key] = .init(namespace: namespace, key: key, value: value)
        }
        return result
    }

    func testLargeSearchMatchesSerialRanking() async {
        var tags = Self.translations(count: 12_289)
        let first = TagTranslation(namespace: .artist, key: "café", value: "Coffee")
        tags["first"] = first
        tags["duplicate"] = .init(namespace: .artist, key: first.key, value: "珈琲")
        tags["other"] = .init(namespace: .artist, key: "café noir", value: "黒")
        tags["phrase"] = .init(namespace: .other, key: "rare moon", value: "月")

        for (text, limit) in [
            ("a:", 5), ("a:CAFE\u{301}", 2), ("group：月光", 3), ("日の出", 5),
            (#"l:english$ -A:"blue s"#, 5), ("rare moon", 5), ("sky", 16),
            ("missing", 5), ("a:finished$", 5), ("sky", 0), ("sky", 17)
        ] {
            let expected = TagSuggestionEngine.suggestions(for: text, translations: tags, maximumCount: limit)
            let matches = await TagSuggestionEngine.matches(for: text, translations: tags, maximumCount: limit)
            XCTAssertEqual(matches, expected, text)
        }

        let duplicates = await TagSuggestionEngine.matches(for: "café", translations: tags, maximumCount: 2)
        XCTAssertEqual(duplicates.map(\.tag.key), ["café"])
        let suffixes = await TagSuggestionEngine.matches(for: "rare moon", translations: tags, maximumCount: 5)
        XCTAssertEqual(suffixes.map(\.originalKeyword), ["rare moon", "moon", "moon", "moon", "moon"])
    }

    func testRankingAndTranslatedCompletion() throws {
        let both = TagTranslation(namespace: .artist, key: "moon", value: "MOON")
        let translated = TagTranslation(namespace: .artist, key: "full moon", value: "満月 **夜空**")
        let tags = ["both": both, "translated": translated]
        let results = TagSuggestionEngine.suggestions(for: "moon", translations: tags)
        XCTAssertEqual(results.map(\.tag), [both, translated])
        XCTAssertEqual(results.first?.weight, 12.5)
        let match = try XCTUnwrap(TagSuggestionEngine.suggestions(for: "title -a：夜空", translations: tags).first)
        XCTAssertEqual(match.originalKeyword, "-a:夜空")
        XCTAssertEqual(TagSuggestionEngine.completing("title -a：夜空", with: match), #"title -a:"full moon$" "#)
        XCTAssertEqual(TagSuggestionEngine.completing("title -a:月", with: match), "title -a:月")
    }

    func testCancelledSearchReturnsNoSuggestions() async {
        let tags = Self.translations(count: 8_192)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await TagSuggestionEngine.matches(for: "sky", translations: tags, maximumCount: 5)
        }
        let matches = await task.value
        XCTAssertTrue(matches.isEmpty)
    }

    func testLookupKeepsCurrentTranslationAndColonRules() {
        let tag = TagTranslation(namespace: .artist, key: "name", value: "名前 **別名**")
        var translator = TagTranslator(translations: ["artistname": tag, "a:b:c": tag, "name": tag])
        for word in ["artist:name", ":artist::name:"] {
            XCTAssertEqual(translator.lookup(word: word, returnOriginal: false).0, "artist:" + tag.displayValue)
        }
        for word in ["name", "a:b:c"] {
            XCTAssertEqual(translator.lookup(word: word, returnOriginal: false).0, tag.displayValue)
        }
        XCTAssertNil(translator.lookup(word: "artist:", returnOriginal: false).1)
        XCTAssertNil(translator.lookup(word: "artist:name", returnOriginal: true).1)

        let revision = translator.renderRevision
        let replacement = TagTranslation(namespace: .artist, key: "name", value: "新名", description: "new")
        translator.translations["artistname"] = replacement
        XCTAssertEqual(translator.renderRevision, revision)
        let result = translator.lookup(word: "artist:name", returnOriginal: false)
        XCTAssertEqual(result.0, "artist:新名")
        XCTAssertEqual(result.1, replacement)
        translator.hasCustomTranslations = true
        XCTAssertNotEqual(translator.renderRevision, revision)
    }

    func testLookupPreservesExactMarkdownBytesAndMetadata() {
        var translator = TagTranslator()
        for (index, text) in ["café", "cafe\u{301}", "café", String(repeating: "長", count: 400)].enumerated() {
            let tag = TagTranslation(namespace: .group, key: "one", value: text, description: "\(index)")
            translator.translations["groupone"] = tag
            let result = translator.lookup(word: "group:one", returnOriginal: false)
            XCTAssertEqual(Array(result.0.utf8), Array(("group:" + tag.displayValue).utf8))
            XCTAssertEqual(result.1?.description, tag.description)
        }
    }

    func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1", "Set EH_PERF=1")
        let tags = Self.translations(count: 16_385)
        let translator = TagTranslator(translations: tags)
        let queries = ["sky", "moon 14", "星空", "日の出", "a:", "title -g:蓝天", "absent"]
        let words = Self.translations(count: 256).values.map { $0.namespace.rawValue + ":" + $0.key }.sorted()

        func checksum(_ text: String, _ previous: UInt64) -> UInt64 {
            text.utf8.reduce(previous) { ($0 &* 31) &+ UInt64($1) }
        }

        func completion() async -> UInt64 {
            var sum: UInt64 = 0
            for query in queries {
                let matches = await TagSuggestionEngine.matches(for: query, translations: tags, maximumCount: 5)
                for match in matches {
                    sum = checksum(match.id, checksum(match.originalKeyword, sum)) &+ UInt64(match.weight.bitPattern)
                }
            }
            return sum
        }

        func lookup() -> UInt64 {
            var sum: UInt64 = 0
            for _ in 0..<16 {
                for word in words {
                    sum = checksum(translator.lookup(word: word, returnOriginal: false).0, sum)
                }
            }
            return sum
        }

        let expectedCompletion = await completion()
        let expectedLookup = lookup()
        XCTAssertNotEqual(expectedCompletion, 0)
        XCTAssertNotEqual(expectedLookup, 0)
        var completionTimes = [Double]()
        var lookupTimes = [Double]()
        for _ in 0..<7 {
            let start = CFAbsoluteTimeGetCurrent()
            let completionSum = await completion()
            let middle = CFAbsoluteTimeGetCurrent()
            let lookupSum = lookup()
            let end = CFAbsoluteTimeGetCurrent()
            completionTimes.append((middle - start) * 1000)
            lookupTimes.append((end - middle) * 1000)
            XCTAssertEqual(completionSum, expectedCompletion)
            XCTAssertEqual(lookupSum, expectedLookup)
        }
        print("EH_PERF Tags completion samples=7 median_ms=\(completionTimes.sorted()[3]) checksum=\(expectedCompletion)")
        print("EH_PERF Tags lookup samples=7 median_ms=\(lookupTimes.sorted()[3]) checksum=\(expectedLookup)")
    }
}
