//
//  PerfParserTests.swift
//  EhPandaTests
//

import CoreFoundation
import Kanna
import XCTest
@testable import EhPanda

final class PerfParserTests: XCTestCase, TestHelper {
    private func extendedDocument(_ rows: String) throws -> HTMLDocument {
        try Kanna.HTML(html: """
            <div id="dms"><select onchange="inline_set=dm_e">
            <option selected="selected">Extended</option></select></div>
            <table>\(rows)</table>
            """, encoding: .utf8)
    }

    private func row(
        _ id: Int, date: String = "2000-01-01 00:00", images: String? = nil,
        uploader: String = "<a href='/uploader/alice'>Alice</a>"
    ) -> String {
        let cover = images ?? "<div><a><img src='https://example.org/\(id).jpg'></a></div>"
        return """
            <tr><td>\(cover)</td><td><div class="gl3e">
            <div onclick="category()">Manga</div><div onclick="posted()">\(date)</div>
            <div class="ir" style="background-position:-16px -21px"></div>
            <div>\(uploader)</div><div>1 page</div></div>
            <a href="https://example.org/g/\(id)/token/"><div class="glink">Title \(id)</div>
            <div class="gtl" title="language:english">english</div></a></td></tr>
            """
    }

    func testExtendedCoverSelectionAndInvalidRows() throws {
        let images = """
            <div><img src="early.jpg"><div><a><img data-src="cover.jpg" src="placeholder.jpg"></a>
            <img src="ignored.jpg"></div></div>
            <div><img src="https://ehgt.org/g/t.png"></div><div><img src="https://ehgt.org/g/td.png"></div>
            <div><img alt="T" src="other.png"></div>
            """
        let document = try extendedDocument(
            row(1, images: images) + row(2, date: "invalid")
            + row(3, images: "<div><img alt='T' src='icon.png'><img src='second.jpg'></div>")
            + row(4, date: "2000-01-01 00:01", uploader: "(Disowned)")
        )
        let galleries = try Parser.parseGalleries(doc: document)
        XCTAssertEqual(galleries.map(\.gid), ["1", "4"])
        XCTAssertEqual(galleries.map { $0.coverURL?.absoluteString }, ["cover.jpg", "https://example.org/4.jpg"])
        XCTAssertEqual(galleries.map(\.uploader), ["Alice", "(Disowned)"])
        XCTAssertEqual(galleries.map { $0.postedDate.timeIntervalSince1970 }, [946684800, 946684860])
        XCTAssertEqual(galleries.first?.rating, 3.5)
        XCTAssertEqual(galleries.first?.pageCount, 1)
        XCTAssertEqual(galleries.first?.tags.first?.contents.first?.text, "english")
    }

    func testCompactFallbackUsesRowUploader() throws {
        let document = try Kanna.HTML(html: """
            <table><tr><td class="gl2c"><div><img src="cover.jpg"></div>
            <div>Manga</div><div onclick="posted()">2000-01-01 00:00</div><div>2 pages</div>
            <div class="ir" style="background-position:0px"></div><div>(Disowned)</div></td>
            <td class="gl3c glname"><a href="/g/42/token/"><span class="glink">Title</span></a></td>
            <td class="glhide"><div><a href="/uploader/bob">Bob</a></div></td></tr></table>
            """, encoding: .utf8)
        let gallery = try XCTUnwrap(Parser.parseGalleries(doc: document).first)
        XCTAssertEqual(gallery.gid, "42")
        XCTAssertEqual(gallery.uploader, "Bob")
        XCTAssertEqual(gallery.pageCount, 2)
    }

    func testBannedListStillThrows() throws {
        let document = try htmlDocument(filename: .ipBanned)
        XCTAssertThrowsError(try Parser.parseGalleries(doc: document)) { error in
            XCTAssertEqual(error as? AppError, .ipBanned(.minutes(59, seconds: 48)))
        }
    }

    func testBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let fixtures: [HTMLFilename] = [
            .frontPageMinimalList, .frontPageMinimalPlusList, .frontPageCompactList,
            .frontPageExtendedList, .frontPageThumbnailList, .toplistsCompactList
        ]
        var documents = try fixtures.map { try htmlDocument(filename: $0) }
        documents.append(try extendedDocument((1...100).map { row($0) }.joined()))

        func sample() throws -> (milliseconds: Double, checksum: UInt64) {
            let start = CFAbsoluteTimeGetCurrent()
            let lists = try documents.map { try Parser.parseGalleries(doc: $0) }
            let milliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000

            XCTAssertEqual(lists.map(\.count), [100, 100, 100, 100, 100, 50, 100])
            var checksum: UInt64 = 0
            for gallery in lists.joined() {
                let fields = "\(gallery.gid)|\(gallery.pageCount)|\(Int(gallery.postedDate.timeIntervalSince1970))"
                    + "|\(gallery.coverURL?.absoluteString ?? "")|\(gallery.uploader ?? "")\n"
                for byte in fields.utf8 {
                    checksum = checksum &* 31 &+ UInt64(byte)
                }
            }
            return (milliseconds, checksum)
        }

        let expected = try sample().checksum
        var samples = [Double]()
        for _ in 0..<7 {
            let result = try autoreleasepool { try sample() }
            XCTAssertEqual(result.checksum, expected)
            samples.append(result.milliseconds)
        }
        let median = samples.sorted()[samples.count / 2]
        print("EH_PERF Parser median_ms=\(median) samples=\(samples.count) galleries=650 checksum=\(expected)")
    }
}
