//
//  AppIntentsTests.swift
//  EhPandaTests
//

import XCTest
import ComposableArchitecture
import CoreSpotlight
import ImageIO
import Kingfisher
import SwiftUI
import CryptoKit
import Vision
import os
@testable import EhPanda

final class AppIntentsTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        let suiteName = "AppIntentsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        _ = AppIntentNavigationStore.shared.consume()
        defaults = nil
        super.tearDown()
    }

    func testNavigationRoutePersistsAcrossStoreInstancesAndIsConsumedOnce() {
        let writer = AppIntentNavigationStore(defaults: defaults)
        let reader = AppIntentNavigationStore(defaults: defaults)
        let route = AppIntentRoute.gallery(gid: "12345", readingProgress: 17)

        writer.enqueue(route)

        XCTAssertEqual(reader.consume(), route)
        XCTAssertNil(reader.consume())
    }

    func testNewestNavigationRouteReplacesAnUnconsumedRoute() {
        let store = AppIntentNavigationStore(defaults: defaults)

        store.enqueue(.section(.cache))
        store.enqueue(.search("artist:example"))

        XCTAssertEqual(store.consume(), .search("artist:example"))
    }

    func testMalformedNavigationRouteIsDiscarded() {
        let store = AppIntentNavigationStore(defaults: defaults)
        let key = "appIntent.pendingNavigationRoute"
        defaults.set(Data("not-json".utf8), forKey: key)

        XCTAssertNil(store.consume())
        XCTAssertNil(defaults.data(forKey: key))
    }

    func testSearchIntentTrimsTextAndQueuesSearchRoute() async throws {
        _ = AppIntentNavigationStore.shared.consume()

        _ = try await SearchGalleriesIntent(query: "  artist:example  ").perform()

        XCTAssertEqual(
            AppIntentNavigationStore.shared.consume(),
            .search("artist:example")
        )
    }

    func testBlankSearchIntentDoesNotQueueNavigation() async throws {
        _ = AppIntentNavigationStore.shared.consume()

        _ = try await SearchGalleriesIntent(query: "  \n ").perform()

        XCTAssertNil(AppIntentNavigationStore.shared.consume())
    }

    func testOpenSectionIntentQueuesRequestedSection() async throws {
        _ = AppIntentNavigationStore.shared.consume()

        _ = try await OpenSectionIntent(section: .cache).perform()

        XCTAssertEqual(
            AppIntentNavigationStore.shared.consume(),
            .section(.cache)
        )
    }

    @MainActor
    func testAppWindowNavigationStateIsIndependent() {
        var primaryWindow = AppReducer.State()
        var secondaryWindow = AppReducer.State()

        primaryWindow.navigateToSection(.search)
        secondaryWindow.navigateToSection(.cache)

        XCTAssertEqual(primaryWindow.tabBarState.tabBarItemType, .search)
        XCTAssertNil(primaryWindow.moreState.route)
        XCTAssertEqual(secondaryWindow.tabBarState.tabBarItemType, .cache)
        XCTAssertNil(secondaryWindow.moreState.route)
    }

    @MainActor
    func testIPadNavigationSelectsEveryDestinationDirectly() {
        var state = AppReducer.State()

        state.navigateToSection(.cache, usesNativeTabs: true)

        XCTAssertEqual(state.tabBarState.tabBarItemType, .cache)
        XCTAssertNil(state.moreState.route)

        state.navigateToSection(.more, usesNativeTabs: true)

        XCTAssertEqual(state.tabBarState.tabBarItemType, .setting)
        XCTAssertNil(state.moreState.route)
    }

    func testIPadNativeTabsReplaceMoreWithoutDroppingDestinations() {
        XCTAssertEqual(
            Set(AppNavigationItem.iPadItems),
            Set(AppNavigationItem.allCases).subtracting([.more])
        )
        XCTAssertEqual(AppNavigationItem.iPadItems.first, .home)
        XCTAssertFalse(AppNavigationItem.iPadItems.contains(.more))
    }

    func testGallerySceneValueRoundTripsThroughStateRestorationData() throws {
        let value = GallerySceneValue(gid: "12345")

        let data = try JSONEncoder().encode(value)

        XCTAssertEqual(try JSONDecoder().decode(GallerySceneValue.self, from: data), value)
    }

    func testGallerySceneActivityRoutesToGalleryWindow() throws {
        let activity = GallerySceneActivity.make(
            gid: "12345",
            title: "Gallery Title"
        )

        XCTAssertEqual(activity.activityType, GallerySceneActivity.activityType)
        XCTAssertEqual(
            activity.targetContentIdentifier,
            GallerySceneActivity.targetContentIdentifier
        )
        XCTAssertEqual(activity.title, "Gallery Title")
        XCTAssertTrue(activity.requiredUserInfoKeys?.contains("gid") == true)
        XCTAssertEqual(
            GallerySceneActivity.sceneValue(from: activity),
            GallerySceneValue(gid: "12345")
        )
    }

    func testGallerySceneActivityRejectsMissingGalleryID() {
        let activity = NSUserActivity(
            activityType: GallerySceneActivity.activityType
        )

        XCTAssertNil(GallerySceneActivity.sceneValue(from: activity))
    }

    func testGallerySceneActivityPreservesSheetDetachmentToken() throws {
        let token = UUID()
        let activity = GallerySceneActivity.make(
            gid: "12345",
            detachmentToken: token
        )

        XCTAssertEqual(
            GallerySceneActivity.detachmentToken(from: activity),
            token
        )
        XCTAssertTrue(
            try XCTUnwrap(activity.requiredUserInfoKeys)
                .contains("detachmentToken")
        )
    }

    @MainActor
    func testDetailSessionsUseIndependentCancellationScopes() {
        let first = DetailReducer.State()
        let second = DetailReducer.State()

        XCTAssertNotEqual(first.cancellationScope, second.cancellationScope)
        XCTAssertNotEqual(
            first.readingState.cancellationScope,
            second.readingState.cancellationScope
        )
        XCTAssertNotEqual(
            first.previewsState.cancellationScope,
            second.previewsState.cancellationScope
        )
    }

    @MainActor
    func testLegacySettingsKeepSystemIntegrationsDisabled() throws {
        var setting = Setting()
        setting.enablesSystemContentSearch = true
        setting.displaysCoversInSystemSearch = true
        setting.enablesVisualSearch = true
        let encoded = try JSONEncoder().encode(setting)
        var legacyJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        legacyJSON.removeValue(forKey: "enablesSystemContentSearch")
        legacyJSON.removeValue(forKey: "displaysCoversInSystemSearch")
        legacyJSON.removeValue(forKey: "enablesVisualSearch")

        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let decoded = try JSONDecoder().decode(Setting.self, from: legacyData)

        XCTAssertFalse(decoded.enablesSystemContentSearch)
        XCTAssertFalse(decoded.displaysCoversInSystemSearch)
        XCTAssertFalse(decoded.enablesVisualSearch)
    }

    func testSearchTextExtractorPrefersTitlesAndFiltersInterfaceText() {
        let queries = GallerySearchTextExtractor.queries(from: [
            .init(text: "Read", confidence: 0.99, isTitle: true),
            .init(text: " A Manga Title! ", confidence: 0.81, isTitle: true),
            .init(text: "A Manga Title", confidence: 0.78, isTitle: false),
            .init(text: "作者 名称", confidence: 0.92, isTitle: false),
            .init(text: "x", confidence: 0.99, isTitle: true),
            .init(text: "Low confidence", confidence: 0.1, isTitle: true)
        ])

        XCTAssertEqual(queries, ["A Manga Title", "作者 名称"])
    }

    func testVisualSearchRankerRewardsRelatedTitlesAndExactImages() {
        let ranker = GalleryVisualSearchRanker(queries: ["A Manga Title"])
        let related = ranker.textScore(title: "A Manga Title Vol. 2")
        let unrelated = ranker.textScore(title: "Completely Different")

        XCTAssertEqual(
            GalleryVisualSearchRanker(queries: ["Exact Title"]).textScore(title: "Exact Title"),
            1
        )
        XCTAssertGreaterThan(related, unrelated)
        XCTAssertGreaterThan(
            GalleryVisualSearchRanker.combinedScore(text: related, imageDistance: 0),
            GalleryVisualSearchRanker.combinedScore(text: related, imageDistance: 10)
        )
    }

    func testVisualSearchPreservesRankAndDoesNotPersistOCRText() {
        let entities = (1...7).reversed().map { GalleryEntity(gallery: makeGallery(gid: String($0))) }
        let scope = VisualSearchScope(site: .ehentai, allowedSite: .ehentai, isPrivate: false)
        let route = VisualGallerySearchOutput(query: "recognized title", entities: entities, scope: scope).navigationRoute
        XCTAssertEqual(route, .visual(.init(ids: entities.map(\.id), query: "recognized title", scope: scope)))
        let store = AppIntentNavigationStore(defaults: defaults)
        store.enqueue(.search("stale"))
        store.enqueue(route)
        XCTAssertNil(AppIntentNavigationStore(defaults: defaults).consume())
        XCTAssertEqual(store.consume(), route)
        XCTAssertNil(store.consume())
        let empty = VisualGallerySearchOutput(query: "recognized title", entities: [], scope: scope, onlineFailed: true)
        XCTAssertEqual(empty.navigationRoute, .visual(.init(
            ids: [], query: "recognized title", scope: scope, onlineFailed: true
        )))
    }

    @MainActor func testDroppedImagesAreIgnoredButGalleryLinksStillOpen() throws {
        let file = URL(fileURLWithPath: "/tmp/cover.jpg")
        let image = try XCTUnwrap(URL(string: "https://example.org/page.jpg"))
        let deepLink = try XCTUnwrap(URL(string: "ehpanda://e-hentai.org/g/123/token/"))
        let gallery = try XCTUnwrap(URL(string: "https://e-hentai.org/g/123/token/"))
        XCTAssertNil(TabBarView.droppedGalleryURL(in: [file, image]))
        XCTAssertEqual(TabBarView.droppedGalleryURL(in: [image, deepLink]), gallery)
        XCTAssertEqual(TabBarView.droppedGalleryURL(in: [gallery]), gallery)
    }

    @MainActor func testSystemVisualRouteOpensResultsWithoutInAppPicker() async {
        let key = "appIntent.enablesVisualSearch"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        for isPad in [false, true] {
            var state = AppReducer.State()
            state.settingState.setting.tabBarItems = [.home, .favorites]
            let store = Store(initialState: state) { AppReducer() } withDependencies: {
                $0.deviceClient = DeviceClient(
                    isPad: { isPad }, absWindowW: { 0 }, absWindowH: { 0 }, touchPoint: { nil }
                )
            }
            UserDefaults.standard.set(true, forKey: key)
            let scope = AppIntentPreferences.visualSearchScope
            let results = VisualSearchResults(ids: ["123"], query: "", scope: scope)
            UserDefaults.standard.set(false, forKey: key)
            await store.send(.handleIntentRoute(.visual(results))).finish()
            XCTAssertNil(store.searchRootState.route)
            UserDefaults.standard.set(true, forKey: key)
            let otherSite: GalleryHost = scope.site == .ehentai ? .exhentai : .ehentai
            for stale in [
                VisualSearchScope(site: otherSite, allowedSite: nil, isPrivate: false),
                VisualSearchScope(site: scope.site, allowedSite: nil, isPrivate: true),
                VisualSearchScope(site: scope.site, allowedSite: scope.uploadHost, isPrivate: false,
                                  generation: BrowsingSession.snapshot.generation &- 2),
                VisualSearchScope(site: scope.site, allowedSite: scope.uploadHost == nil ? scope.site : nil,
                                  isPrivate: false)
            ] {
                let staleResults = VisualSearchResults(ids: ["123"], query: "old", scope: stale)
                await store.send(.handleIntentRoute(.visual(staleResults))).finish()
                XCTAssertNil(store.searchRootState.route)
                XCTAssertEqual(store.tabBarState.tabBarItemType, .home)
            }
            let empty = VisualSearchResults(ids: [], query: "", scope: scope)
            await store.send(.handleIntentRoute(.visual(empty))).finish()
            XCTAssertEqual(store.searchRootState.route, .visual(empty))
            await store.send(.handleIntentRoute(.visual(results))).finish()
            XCTAssertEqual(store.searchRootState.route, .visual(results))
            XCTAssertEqual(store.tabBarState.tabBarItemType, isPad ? .search : .more)
            XCTAssertEqual(store.moreState.route, isPad ? nil : .search)
        }
    }

    func testCancelledVisualSearchDoesNotProduceAnEmptyRoute() async throws {
        let key = "appIntent.enablesVisualSearch"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        let scope = AppIntentPreferences.visualSearchScope
        XCTAssertTrue(scope.isCurrent)
        let image = try syntheticCover()
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await GalleryVisualSearchService.shared.search(image: image, scope: scope)
        }.value
        XCTAssertNil(result)
    }

    func testVisualSearchNoticesMatchPermissionsAndSite() {
        let online = VisualSearchScope(site: .ehentai, allowedSite: .ehentai, isPrivate: false)
        let off = VisualSearchScope(site: .ehentai, allowedSite: nil, isPrivate: false)
        let changed = VisualSearchScope(site: .exhentai, allowedSite: .ehentai, isPrivate: false)
        let hidden = VisualSearchScope(site: .ehentai, allowedSite: .ehentai, isPrivate: true)
        XCTAssertEqual(online.uploadHost, .ehentai)
        XCTAssertEqual(online.mode, .online)
        XCTAssertEqual(off.mode, .disabled)
        XCTAssertEqual(changed.mode, .disabled)
        XCTAssertEqual(hidden.mode, .privateBrowsing)
        for scope in [off, changed, hidden] { XCTAssertNil(scope.uploadHost) }
        for scope in [online, off, changed, hidden] {
            XCTAssertTrue(scope.disclosure.contains(scope.site.rawValue))
        }
        XCTAssertEqual(Set([online, off, hidden].map(\.status)).count, 3)
        XCTAssertEqual(Set([online, off, hidden].map(\.emptyHint)).count, 3)
    }

    @MainActor func testVisualEmptyResultsPresentSearchScope() async throws {
        let previous = try await activeWindow()
        let scene = try XCTUnwrap(previous.windowScene)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous.makeKey()
        }
        let scopes = [
            VisualSearchScope(site: .ehentai, allowedSite: nil, isPrivate: false),
            VisualSearchScope(site: .exhentai, allowedSite: .exhentai, isPrivate: false),
            VisualSearchScope(site: .ehentai, allowedSite: .ehentai, isPrivate: true)
        ]
        let cases = scopes.map { VisualSearchResults(ids: [], query: "", scope: $0) }
            + [VisualSearchResults(ids: [], query: "", scope: scopes[1], onlineFailed: true)]
        for results in cases {
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                VisualResultsView(results: results, user: .init(), setting: .constant(Setting()),
                                  blurRadius: 0, tagTranslator: .init(), search: { _ in })
            })
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(450))
            let rendered = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: rendered)
            attachment.name = results.onlineFailed ? "VisualSearch-failed" : "VisualSearch-\(results.scope.mode.rawValue)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testVisualRankerIncludesDeepLibraryAndExcludesUnrelatedHistory() {
        let galleries = (1...150).map { makeGallery(gid: String($0), title: "Book \($0)") }
        let matches = GalleryVisualSearchService.candidates(
            galleries: galleries, queries: [], alternateTitles: [:],
            distances: ["1": 1.1, "2": 0.72, "3": .nan, "4": 0.12, "149": 0.01], imageIDs: ["150"]
        )
        XCTAssertEqual(VisualMatch.ranked(matches).map(\.gallery.id), ["149", "150"])
        let translated = GalleryVisualSearchService.candidates(
            galleries: galleries, queries: ["夏の花火"], alternateTitles: ["141": "夏の花火"],
            distances: ["141": 1.2], imageIDs: []
        )
        XCTAssertEqual(VisualMatch.ranked(translated).map(\.gallery.id), ["141"])
    }

    func testVisualRankingPreservesMultilingualScoresAndOrder() {
        let galleries = [
            makeGallery(gid: "1", title: "Ｃａｆé noir"),
            makeGallery(gid: "2", title: "夏の花火 | Summer"),
            makeGallery(gid: "3", title: "Station"),
            makeGallery(gid: "4", title: "abcde"),
            makeGallery(gid: "5", title: "abcd"),
            makeGallery(gid: "6", title: "unrelated")
        ]
        let matches = GalleryVisualSearchService.candidates(
            galleries: galleries, queries: ["caFE noir", "夏の花火", "abcdf", "..."],
            alternateTitles: ["3": "夏 の 花火", "4": "abcde"], distances: [:], imageIDs: []
        )
        XCTAssertEqual(matches.map(\.gallery.id), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(matches.map(\.textScore), [1, 1, 1, 0.75, 0.8])
        XCTAssertEqual(VisualMatch.ranked(matches).map(\.gallery.id), ["1", "2", "3", "5", "4"])
        XCTAssertEqual(GalleryVisualSearchRanker(queries: ["alpha beta"]).textScore(title: "alpha"), 0.8)
        XCTAssertEqual(GalleryVisualSearchRanker(queries: ["あい"]).textScore(title: "あ"), 0.5)
        XCTAssertEqual(GalleryVisualSearchRanker(queries: ["."]).textScore(title: "-"), 0)
    }

    func testVisualLibraryRankingCost() {
        let galleries = (1...1_000).map { makeGallery(gid: String($0), title: "[Studio] 星の旅 \($0) | Evening Vol. \($0)") }
        let alternate = Dictionary(uniqueKeysWithValues: galleries.map { ($0.id, "Voyage numéro " + $0.id) })
        let queries = ["星の旅 973", "Étoile 52", "Rainy day"]
        var samples = [Double]()
        for _ in 0..<6 {
            let start = CFAbsoluteTimeGetCurrent()
            let matches = GalleryVisualSearchService.candidates(
                galleries: galleries, queries: queries, alternateTitles: alternate,
                distances: [:], imageIDs: []
            )
            samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            XCTAssertEqual(matches.count, galleries.count)
            XCTAssertEqual(VisualMatch.ranked(matches).first?.gallery.id, "973")
        }
        print("VisualRank 1000 x 3 ms (warmup first):", samples)
    }

    func testVisualVerificationRejectsWeakAndAmbiguousCandidates() {
        XCTAssertTrue(CoverVerification.confirmed([:]).isEmpty)
        XCTAssertTrue(CoverVerification.confirmed(["1": 0.68]).isEmpty)
        XCTAssertTrue(CoverVerification.confirmed(["1": 0.86, "2": 0.85]).isEmpty)
        let confirmed = CoverVerification.confirmed(["1": 0.87, "2": 0.60])
        XCTAssertEqual(confirmed, ["1": 0.87])
        let galleries = [makeGallery(gid: "1"), makeGallery(gid: "2")]
        for distances in [[:], ["1": 0.78, "2": 0.56]] {
            let matches = GalleryVisualSearchService.candidates(
                galleries: galleries, queries: [], alternateTitles: [:],
                distances: distances, imageIDs: [], verifiedCovers: confirmed
            )
            XCTAssertEqual(VisualMatch.ranked(matches).map(\.gallery.id), ["1"])
        }
    }

    func testVerifiedVisualPreviewOrderIsIndependentOfOCR() {
        let galleries = [makeGallery(gid: "2"), makeGallery(gid: "1"), makeGallery(gid: "3", title: "Full match")]
        let confirmed = CoverVerification.confirmed(["1": 0.99, "2": 0.99, "3": 0.94])
        for queries in [["Full match"], []] {
            let candidates = GalleryVisualSearchService.candidates(
                galleries: galleries, queries: queries, alternateTitles: ["2": "Full match"],
                distances: ["1": 0.78, "3": 0.01], imageIDs: [], verifiedCovers: confirmed
            )
            XCTAssertEqual(VisualMatch.ranked(candidates).map(\.gallery.id), ["1", "2", "3"])
        }
    }

    func testVisualVerificationReusesSourcePatternsAcrossPageFallback() throws {
        let image = try syntheticCover()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        try XCTUnwrap(VisualImage.jpeg(image, maxSize: 320)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let covers = ["1": VisualCoverIndex.Snapshot(url: file.appendingPathExtension("missing"), revision: "1")]
        let pages = [DatabaseClient.VisualPage(gid: "2", url: file)]
        var independent = [Double]()
        var shared = [Double]()
        for _ in 0..<6 {
            let start = CFAbsoluteTimeGetCurrent()
            var first = CoverVerification(image: image)
            let a = first.matches(distances: [:], covers: covers)
            var second = CoverVerification(image: image)
            let b = second.cachedPages(pages: pages) { $0 }
            let middle = CFAbsoluteTimeGetCurrent()
            var both = CoverVerification(image: image)
            let c = both.matches(distances: [:], covers: covers)
            let d = both.cachedPages(pages: pages) { $0 }
            let end = CFAbsoluteTimeGetCurrent()
            XCTAssertTrue(a.isEmpty)
            XCTAssertNotNil(b["2"])
            XCTAssertEqual(a, c)
            XCTAssertEqual(b, d)
            independent.append((middle - start) * 1_000)
            shared.append((end - middle) * 1_000)
        }
        print("VisualVerify 800x1600 fallback ms (warmup first):", independent, shared)
    }

    func testVisualShortlistMatchesFullSort() {
        for count in [0, 1, 23, 24, 25, 47, 48, 49, 95, 96, 97, 277, 1_000] {
            let ids = (0..<count).map { String(10000 + $0) }
            var distances = [String: Double]()
            for (index, id) in ids.enumerated() {
                switch index % 13 {
                case 0: continue
                case 1: distances[id] = .nan
                case 2: distances[id] = -.infinity
                case 3: distances[id] = -0.1
                default: distances[id] = Double(index % 7) / 10
                }
            }
            let expected = ids.sorted {
                let a = distances[$0].flatMap { $0 >= 0 ? $0 : nil } ?? .infinity
                let b = distances[$1].flatMap { $0 >= 0 ? $0 : nil } ?? .infinity
                return a == b ? $0 < $1 : a < b
            }.prefix(48)
            for order in [ids, Array(ids.reversed())] {
                XCTAssertEqual(CoverVerification.shortlist(ids: order, distances: distances), Array(expected))
                XCTAssertEqual(CoverVerification.shortlist(ids: order, distances: [:]), Array(ids.prefix(48)))
            }
        }
    }

    func testVisualShortlistCost() {
        let ids = (0..<10_000).map { String(10000 + $0) }
        let distances = Dictionary(uniqueKeysWithValues: ids.enumerated().map {
            ($1, Double(($0 * 7_919) % 10_000) / 10_000)
        })
        var full = [Double]()
        var bounded = [Double]()
        for _ in 0..<6 {
            let start = CFAbsoluteTimeGetCurrent()
            let sorted = ids.sorted { (distances[$0] ?? .infinity) < (distances[$1] ?? .infinity) }
            let middle = CFAbsoluteTimeGetCurrent()
            let shortlist = CoverVerification.shortlist(ids: ids, distances: distances)
            let end = CFAbsoluteTimeGetCurrent()
            XCTAssertEqual(shortlist, Array(sorted.prefix(48)))
            full.append((middle - start) * 1_000)
            bounded.append((end - middle) * 1_000)
        }
        print("VisualShortlist 10000 ms (warmup first):", full, bounded)
    }

    func testVisualVerificationShortlistIsStableAndSkipsMissingFiles() throws {
        let image = try syntheticCover()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        try XCTUnwrap(VisualImage.jpeg(image, maxSize: 120)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let ids = (101...160).map(String.init)
        let cover = VisualCoverIndex.Snapshot(url: file, revision: "1")
        let covers = Dictionary(uniqueKeysWithValues: ids.map { ($0, cover) })
        let equal = covers.mapValues { _ in 0.25 }
        var verification = CoverVerification(image: image)
        for distances in [[:], equal, ["159": .nan, "160": -1, "158": .infinity]] {
            let scores = verification.matches(distances: distances, covers: covers)
            XCTAssertEqual(scores.keys.sorted(), Array(ids.prefix(24)))
        }
        let partial = verification.matches(distances: ["160": 0.01], covers: covers)
        XCTAssertEqual(partial.keys.sorted(), Array(ids.prefix(23)) + ["160"])

        var broken = covers
        for id in ids.prefix(24) {
            broken[id] = .init(url: file.appendingPathExtension(id), revision: "missing")
        }
        let distances = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, Double($0) / 100) })
        let scores = verification.matches(distances: distances, covers: broken)
        XCTAssertEqual(scores.keys.sorted(), Array(ids[24..<48]))
    }

    func testVisualVerificationMatchesResizedCoversAndRejectsBlankImages() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 320, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 0.95, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 480))
        let blank = try XCTUnwrap(context.makeImage())
        XCTAssertNil(CoverVerification.Query(blank))
        context.setFillColor(gray: 0.05, alpha: 1)
        context.fillEllipse(in: CGRect(x: 30, y: 120, width: 220, height: 260))
        context.fill(CGRect(x: 55, y: 25, width: 180, height: 38))
        let original = try XCTUnwrap(context.makeImage())
        let data = try XCTUnwrap(VisualImage.jpeg(original, maxSize: 120))
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let covers = ["1": VisualCoverIndex.Snapshot(url: file, revision: "1")]
        var verification = CoverVerification(image: original)
        var rejected = CoverVerification(image: blank)
        let scores = verification.matches(distances: [:], covers: covers)
        XCTAssertNotNil(CoverVerification.confirmed(scores)["1"])
        XCTAssertTrue(rejected.matches(distances: [:], covers: covers).isEmpty)

        let url = try XCTUnwrap(URL(string: "https://example.org/test.jpg"))
        let pages = [DatabaseClient.VisualPage(gid: "99", url: url)]
        let crop = try XCTUnwrap(original.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 240)))
        for image in [original, crop] {
            var pageVerification = CoverVerification(image: image)
            XCTAssertTrue(pageVerification.matches(distances: [:], covers: [:]).isEmpty)
            let cached = pageVerification.cachedPages(pages: pages) { _ in file }
            let matches = GalleryVisualSearchService.candidates(
                galleries: [makeGallery(gid: "99"), makeGallery(gid: "100")], queries: [], alternateTitles: [:],
                distances: [:], imageIDs: [], verifiedCovers: cached
            )
            XCTAssertEqual(VisualMatch.ranked(matches).map(\.gallery.id), ["99"])
        }
        XCTAssertTrue(verification.cachedPages(pages: pages) { _ in nil }.isEmpty)
        XCTAssertTrue(verification.cachedPages(pages: pages) { $0 }.isEmpty)
        XCTAssertTrue(rejected.cachedPages(pages: pages) { _ in file }.isEmpty)
    }

    func testVisualCacheIgnoresExpiredReaderImages() throws {
        let remote = try XCTUnwrap(URL(string: "https://example.org/\(UUID().uuidString).jpg"))
        let cache = ImageCache.default.diskStorage
        let data = try XCTUnwrap(VisualImage.jpeg(try syntheticCover(), maxSize: 180))
        XCTAssertNil(CoverVerification.cachedFile(for: remote))
        try cache.store(value: data, forKey: remote.cacheKey, expiration: .seconds(60))
        defer { try? cache.remove(forKey: remote.cacheKey) }
        let cached = try XCTUnwrap(CoverVerification.cachedFile(for: remote))
        XCTAssertEqual(try Data(contentsOf: cached), data)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                              ofItemAtPath: cached.path)
        XCTAssertNil(CoverVerification.cachedFile(for: remote))
    }

    func testVisualOCRRemovesFieldPrefixesAndInterfaceLabels() {
        let lines = ["标题：青い空", "Author: Test Writer", "検索", "阅读", "https://example.org"].map {
            GalleryRecognizedLine(text: $0, confidence: 0.92, isTitle: $0.contains("标题"))
        }
        XCTAssertEqual(GallerySearchTextExtractor.queries(from: lines), ["青い空", "Test Writer"])
    }

    @MainActor func testVisualConsentRevocationDoesNotReviveEarlierQueries() async {
        let keys = ["appIntent.enablesVisualSearch", "appIntent.visualUploadHost"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { UserDefaults.standard.set(value, forKey: key) }
        }
        var setting = Setting()
        setting.galleryHost = AppUtil.galleryHost
        setting.enablesVisualSearch = true
        setting.visualUploadHost = setting.galleryHost
        AppIntentPreferences.update(using: setting)
        let online = AppIntentPreferences.visualSearchScope
        XCTAssertEqual(online.uploadHost, setting.galleryHost)
        setting.displaysCoversInSystemSearch.toggle()
        AppIntentPreferences.update(using: setting)
        XCTAssertTrue(online.isCurrent, "Unrelated settings must not cancel requests")

        setting.visualUploadHost = nil
        AppIntentPreferences.update(using: setting)
        XCTAssertFalse(online.isCurrent)
        setting.visualUploadHost = setting.galleryHost
        AppIntentPreferences.update(using: setting)
        XCTAssertFalse(online.isCurrent, "New permission must not restore a revoked upload")
        XCTAssertTrue(AppIntentPreferences.visualSearchScope.isCurrent)

        let digest = SHA256.hash(data: Data("fixture".utf8))
        let cache = VisualUploadCache()
        let old = VisualUploadCache.Key(scope: online, digest: digest)
        let fresh = VisualUploadCache.Key(scope: AppIntentPreferences.visualSearchScope, digest: digest)
        await cache.clear()
        await cache.store(.init(imageIDs: ["2"]), for: fresh)
        await cache.store(.init(imageIDs: ["1"]), for: old)
        let freshHit = await cache.page(for: fresh)
        let staleHit = await cache.page(for: old)
        XCTAssertEqual(freshHit?.imageIDs, ["2"])
        XCTAssertNil(staleHit)

        setting.visualUploadHost = nil
        AppIntentPreferences.update(using: setting)
        let textOnly = AppIntentPreferences.visualSearchScope
        setting.enablesVisualSearch = false
        AppIntentPreferences.update(using: setting)
        setting.enablesVisualSearch = true
        AppIntentPreferences.update(using: setting)
        XCTAssertFalse(textOnly.isCurrent, "Re-enabling must not revive an earlier OCR query")
        XCTAssertTrue(AppIntentPreferences.visualSearchScope.isCurrent)
    }

    func testVisualUploadConsentRequiresCurrentSiteAndMasterSwitch() throws {
        var setting = Setting()
        setting.enablesVisualSearch = true
        XCTAssertNil(setting.visualUploadHost)
        setting.visualUploadHost = .ehentai
        let data = try JSONEncoder().encode(setting)
        XCTAssertEqual(try JSONDecoder().decode(Setting.self, from: data).visualUploadHost, .ehentai)
        var changed = setting
        changed.galleryHost = .exhentai
        XCTAssertNil(changed.visualUploadHost)
        var off = setting
        off.enablesVisualSearch = false
        XCTAssertNil(off.visualUploadHost)
        let staleConsent = SettingChange(before: Setting(), after: setting).applying(to: changed)
        XCTAssertNil(staleConsent.visualUploadHost)
        changed.visualUploadHost = .ehentai
        let mismatched = try JSONEncoder().encode(changed)
        XCTAssertNil(try JSONDecoder().decode(Setting.self, from: mismatched).visualUploadHost)
    }

    private func syntheticCover() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 800, height: 1600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for row in 0..<10 {
            context.setFillColor(red: CGFloat(row) / 10, green: 0.6, blue: 0.3, alpha: 1)
            context.fill(CGRect(x: 0, y: row * 160, width: 800, height: 160))
        }
        return try XCTUnwrap(context.makeImage())
    }

    func testVisualThumbnailsAndUploadAreBoundedAndMetadataFree() throws {
        let image = try syntheticCover()
        let thumbnail = try XCTUnwrap(VisualImage.jpeg(image, maxSize: 240))
        XCTAssertEqual(VisualImage.thumbnail(thumbnail)?.height, 240)
        var entity = GalleryEntity(gallery: makeGallery())
        entity.isVisualResult = true
        XCTAssertNotNil(entity.displayRepresentation.image)
        entity.visualThumbnail = thumbnail
        XCTAssertNotNil(entity.displayRepresentation.image)
        let payload = try XCTUnwrap(VisualImage.jpeg(image, maxSize: 1280))
        let request = try XCTUnwrap(VisualSearchNetwork.uploadRequest(jpeg: payload, site: .ehentai))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.host, "upld.e-hentai.org")
        let body = try XCTUnwrap(request.httpBody)
        let header = try XCTUnwrap(body.range(of: Data("Content-Type: image/jpeg\r\n\r\n".utf8)))
        let fields = String(decoding: body[..<header.lowerBound], as: UTF8.self)
        XCTAssertTrue(fields.contains("name=\"sfile\""))
        XCTAssertTrue(fields.contains("name=\"fs_similar\""))
        XCTAssertFalse(fields.contains("fs_covers"))
        let bytes = body[header.upperBound...]
        let end = try XCTUnwrap(bytes.range(of: Data([0xff, 0xd9]), options: .backwards))
        let jpeg = bytes[..<end.upperBound]
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight as String] as? Int, 1280)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary as String])
    }

    @MainActor private func enableVisualUpload() -> VisualSearchScope {
        let keys = ["appIntent.enablesVisualSearch", "appIntent.visualUploadHost"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        addTeardownBlock {
            for (key, value) in zip(keys, previous) { UserDefaults.standard.set(value, forKey: key) }
        }
        var setting = Setting()
        setting.galleryHost = AppUtil.galleryHost
        setting.enablesVisualSearch = true
        setting.visualUploadHost = setting.galleryHost
        AppIntentPreferences.update(using: setting)
        return AppIntentPreferences.visualSearchScope
    }

    @MainActor func testOverlappingVisualQueriesUploadOnlyOnce() async throws {
        let scope = enableVisualUpload()
        let epoch = try XCTUnwrap(BrowsingSession.recordingID)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VisualUploadProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        VisualUploadProtocol.reset()
        await VisualUploadCache.shared.clear()
        let network = VisualSearchNetwork(session: session)
        let image = try syntheticCover()
        async let preview = network.search(image: image, queries: [], filter: Filter(), scope: scope, epoch: epoch)
        async let full = network.search(image: image, queries: [], filter: Filter(), scope: scope, epoch: epoch)
        let responses = await [preview, full]
        XCTAssertFalse(responses.contains(where: \.failed))
        XCTAssertEqual(responses.map(\.imageIDs), [["5"], ["5"]])
        XCTAssertEqual(VisualUploadProtocol.uploads, 1)
        _ = await network.search(image: image, queries: [], filter: Filter(), scope: scope, epoch: epoch)
        XCTAssertEqual(VisualUploadProtocol.uploads, 1)
        await VisualUploadCache.shared.clear()
    }

    @MainActor func testVisualUploadCancellationClearAndRetry() async throws {
        let scope = enableVisualUpload()
        guard scope.isCurrent, scope.uploadHost != nil else { return XCTFail("Upload scope unavailable") }
        let key = VisualUploadCache.Key(scope: scope, digest: SHA256.hash(data: Data("shared".utf8)))
        for clear in [true, false] {
            let cache = VisualUploadCache()
            let gate = AsyncGate()
            let stopped = expectation(description: "Superseded worker cancelled")
            let delayed = Task {
                await cache.matches(for: key) {
                    await gate.wait()
                    XCTAssertTrue(Task.isCancelled)
                    stopped.fulfill()
                    return .init(imageIDs: ["1"])
                }
            }
            await gate.waitUntilBlocked()
            if clear { await cache.clear() } else { delayed.cancel() }
            let discarded = await delayed.value
            XCTAssertTrue(discarded.imageIDs.isEmpty)
            let failure = await cache.matches(for: key) { .init(failed: true) }
            XCTAssertTrue(failure.failed)
            let fresh = await cache.matches(for: key) { .init(imageIDs: ["2"]) }
            XCTAssertEqual(fresh.imageIDs, ["2"])
            await gate.open()
            await fulfillment(of: [stopped], timeout: 2)
            let hit = await cache.matches(for: key) { .init(failed: true) }
            XCTAssertEqual(hit.imageIDs, ["2"])
        }
    }

    @MainActor func testCancellingOneVisualQueryPreservesOtherWaiters() async throws {
        let scope = enableVisualUpload()
        guard scope.isCurrent, scope.uploadHost != nil else { return XCTFail("Upload scope unavailable") }
        let cache = VisualUploadCache()
        let key = VisualUploadCache.Key(scope: scope, digest: SHA256.hash(data: Data("two callers".utf8)))
        let gate = AsyncGate()
        let first = Task {
            await cache.matches(for: key) {
                await gate.wait()
                XCTAssertFalse(Task.isCancelled)
                return .init(imageIDs: ["42"])
            }
        }
        await gate.waitUntilBlocked()
        // Start the second waiter on the cache actor so registration completes
        // before cancelling the original caller, with no timing assumption.
        let second = await cache.joinForTest(key)
        first.cancel()
        let cancelled = await first.value
        XCTAssertTrue(cancelled.imageIDs.isEmpty)
        await gate.open()
        let result = await second.value
        XCTAssertEqual(result.imageIDs, ["42"])
    }

    func testVisualUploadReuseIsScopedToSiteAndSession() async {
        let cache = VisualUploadCache()
        let digest = SHA256.hash(data: Data("synthetic".utf8))
        let site = VisualSearchScope(site: .ehentai, allowedSite: .ehentai, isPrivate: false, generation: 0)
        let key = VisualUploadCache.Key(scope: site, digest: digest)
        await cache.store(.init(failed: true), for: key)
        let failed = await cache.page(for: key)
        XCTAssertNil(failed)
        await cache.store(.init(imageIDs: ["42"]), for: key)
        let hit = await cache.page(for: key)
        let changed = await cache.page(for: .init(
            scope: .init(site: .exhentai, allowedSite: .exhentai, isPrivate: false, generation: 0), digest: digest
        ))
        let another = await cache.page(for: .init(
            scope: .init(site: .ehentai, allowedSite: .ehentai, isPrivate: false, generation: 2), digest: digest
        ))
        let reauthorized = await cache.page(for: .init(
            scope: .init(site: .ehentai, allowedSite: .ehentai, isPrivate: false, generation: 0,
                         authorization: AppIntentPreferences.authorizationRevision &+ 1), digest: digest
        ))
        XCTAssertEqual(hit?.imageIDs, ["42"])
        XCTAssertNil(changed)
        XCTAssertNil(another)
        XCTAssertNil(reauthorized)
        await cache.clear()
        let cleared = await cache.page(for: key)
        XCTAssertNil(cleared)
    }

    func testVisualRedirectsRejectRepostingCrossSiteOrDowngrade() throws {
        let redirects = VisualSearchNetwork.Redirects(site: .ehentai)
        var request = URLRequest(url: GalleryHost.ehentai.url)
        XCTAssertTrue(redirects.allows(request))
        request.httpMethod = "POST"
        XCTAssertFalse(redirects.allows(request))
        for url in ["https://exhentai.org/", "http://e-hentai.org/", "https://e-hentai.org.example.org/"] {
            XCTAssertFalse(redirects.allows(URLRequest(url: try XCTUnwrap(URL(string: url)))))
        }
    }

    func testVisualFileLookupUsesOriginalBytesOnlyWhenRequested() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        let bytes = try XCTUnwrap(VisualImage.jpeg(try syntheticCover(), maxSize: 800))
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let disabled = try await VisualSearchInput.file(file).load(lookup: false)
        XCTAssertNotNil(disabled?.image)
        XCTAssertNil(disabled?.fileID)
        let input = try await VisualSearchInput.file(file).load(lookup: true)
        let fileID = try XCTUnwrap(input?.fileID)
        let digest = Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        for site in GalleryHost.allCases {
            let request = fileID.request(site: site)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.host, site.url.host)
            XCTAssertEqual(request.url?.query, "f_shash=" + digest)
            XCTAssertNil(request.httpBody)
        }
        try Data("not an image".utf8).write(to: file)
        let invalid = try await VisualSearchInput.file(file).load(lookup: true)
        XCTAssertNil(invalid)
    }

    func testVisualImageSearchRejectsOrdinarySiteLists() throws {
        let html = Self.visualFixture
        let site = GalleryHost.ehentai.url
        let frontPage = try VisualSearchNetwork.parse(html, url: site, upload: .ehentai)
        XCTAssertTrue(frontPage.failed)
        XCTAssertTrue(frontPage.galleries.isEmpty)
        let url = try XCTUnwrap(URL(string: "https://e-hentai.org/?f_shash=abc"))
        let result = try VisualSearchNetwork.parse(html, url: url, upload: .ehentai)
        XCTAssertEqual(result.imageIDs, ["5"])
        XCTAssertFalse(result.failed)
        let fileID = VisualSearchNetwork.FileID(data: Data("fixture".utf8))
        let originalURL = try XCTUnwrap(fileID.request(site: .ehentai).url)
        let exact = try VisualSearchNetwork.parse(html, url: originalURL, upload: .ehentai, fileID: fileID)
        XCTAssertEqual(exact.imageIDs, ["5"])
        XCTAssertTrue(exact.exactFile)
        XCTAssertFalse(result.exactFile)
        XCTAssertTrue(try VisualSearchNetwork.parse(html, url: url, upload: .ehentai, fileID: fileID).failed)
        XCTAssertTrue(try VisualSearchNetwork.parse(html, url: originalURL, upload: .exhentai, fileID: fileID).failed)
        let noHits = try VisualSearchNetwork.parse(Data("<div>No hits found</div>".utf8), url: url, upload: .ehentai)
        XCTAssertFalse(noHits.failed)
        XCTAssertTrue(noHits.galleries.isEmpty)
    }

    fileprivate static let visualFixture = Data("""
            <div id="dms"><select onchange="inline_set=dm_e"><option selected="selected">Extended</option></select></div>
            <table><tr><td><div><a><img src="https://example.org/5.jpg"></a></div></td><td><div class="gl3e">
            <div onclick="category()">Manga</div><div onclick="posted()">2000-01-01 00:00</div>
            <div class="ir" style="background-position:-16px -21px"></div>
            <div><a href="/uploader/example">Example</a></div><div>1 page</div></div>
            <a href="https://example.org/g/5/token/"><div class="glink">Book</div>
            <div class="gtl" title="language:english">english</div></a></td></tr></table>
            """.utf8)

    private func enableVisualIndex() {
        let key = "appIntent.enablesVisualSearch"
        let previous = UserDefaults.standard.object(forKey: key)
        addTeardownBlock { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
    }

    func testVisualIndexBacksOffFailuresButRetriesChangedCovers() async {
        enableVisualIndex()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".plist")
        defer { try? FileManager.default.removeItem(at: file) }
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let time = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let index = VisualCoverIndex(file: file, now: { time.withLock { $0 } }) { _ in
            attempts.withLock { $0 += 1 }
            return nil
        }
        let covers = Dictionary(uniqueKeysWithValues: (1...100).map {
            (String($0), VisualCoverIndex.Snapshot(url: file.appendingPathExtension(String($0)), revision: "1"))
        })
        for _ in 0..<5 {
            await index.refresh(covers, request: .init())
            await index.finishPendingWork()
        }
        XCTAssertEqual(attempts.withLock { $0 }, 100)
        var changed = covers
        changed["1"] = .init(url: file.appendingPathExtension("1"), revision: "2")
        await index.refresh(changed, request: .init())
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 101)
        await index.refresh([:], request: .init())
        await index.refresh(changed, request: .init())
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 201)
        await index.clear()
        await index.refresh(changed, request: .init())
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 301)
        time.withLock { $0 += .seconds(30) }
        await index.refresh(changed, request: .init())
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 401)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testVisualIndexCancellingOneWaiterLeavesIndexAndOtherWaiterRunning() async {
        enableVisualIndex()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".plist")
        let gate = AsyncGate()
        let index = VisualCoverIndex(file: file, extract: { _ in
            await gate.wait()
            XCTAssertFalse(Task.isCancelled)
            return nil
        })
        await index.refresh(["1": .init(url: file, revision: "1")], request: .init())
        await gate.waitUntilBlocked()
        let exited = expectation(description: "Dismissed results released before extraction completes")
        let cancelled = await index.waitForTest { exited.fulfill() }
        let otherFinished = OSAllocatedUnfairLock(initialState: false)
        let other = await index.waitForTest { otherFinished.withLock { $0 = true } }
        cancelled.cancel()
        await fulfillment(of: [exited], timeout: 1)
        let active = await index.isIndexing
        XCTAssertTrue(active)
        XCTAssertFalse(otherFinished.withLock { $0 })
        await gate.open()
        await cancelled.value
        await other.value
        XCTAssertTrue(otherFinished.withLock { $0 })
        await index.clear()
    }

    func testVisualIndexWaiterFollowsReplacementWithoutWaitingForStaleExtraction() async {
        enableVisualIndex()
        enum Transition: CaseIterable { case replace, empty, clear }
        for transition in Transition.allCases {
            let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".plist")
            let gate = AsyncGate()
            let replacement = AsyncGate()
            let stopped = expectation(description: "Detached extraction returns")
            let index = VisualCoverIndex(file: file, extract: { url in
                if url == file {
                    await gate.wait()
                    XCTAssertTrue(Task.isCancelled)
                    stopped.fulfill()
                } else {
                    await replacement.wait()
                    XCTAssertFalse(Task.isCancelled)
                }
                return nil
            })
            await index.refresh(["1": .init(url: file, revision: "1")], request: .init())
            await gate.waitUntilBlocked()
            let idle = expectation(description: "Current work finished despite stale extraction")
            let waiter = await index.waitForTest { idle.fulfill() }
            switch transition {
            case .replace:
                let changed = VisualCoverIndex.Snapshot(url: file.appendingPathExtension("2"), revision: "2")
                await index.refresh(["1": changed], request: .init())
                await replacement.waitUntilBlocked()
                await replacement.open()
            case .empty:
                await index.refresh([:], request: .init())
            case .clear:
                await index.clear()
            }
            await fulfillment(of: [idle], timeout: 1)
            let active = await index.isIndexing
            XCTAssertFalse(active)
            await gate.open()
            await waiter.value
            await fulfillment(of: [stopped], timeout: 1)
            await index.clear()
        }
    }

    func testVisualIndexClearCancelsOnlyTheSupersededWorker() async {
        enableVisualIndex()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".plist")
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let gate = AsyncGate()
        let stopped = expectation(description: "Old worker noticed clear")
        let index = VisualCoverIndex(file: file, extract: { _ in
            let number = attempts.withLock { $0 += 1; return $0 }
            if number == 1 {
                await gate.wait()
                XCTAssertTrue(Task.isCancelled)
                stopped.fulfill()
            } else {
                XCTAssertFalse(Task.isCancelled)
            }
            return nil
        })
        let covers = ["1": VisualCoverIndex.Snapshot(url: file, revision: "1")]
        await index.refresh(covers, request: .init())
        await gate.waitUntilBlocked()
        await index.refresh(covers, request: .init())
        await index.clear()
        await index.refresh(covers, request: .init())
        await index.finishPendingWork()
        await gate.open()
        await fulfillment(of: [stopped], timeout: 2)
        await index.refresh(covers, request: .init())
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 2)
        await index.clear()
    }

    func testVisualIndexDetachedWorkerCannotReleaseNewWaiters() async {
        enableVisualIndex()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".plist")
        let old = AsyncGate()
        let current = AsyncGate()
        let staleReturned = expectation(description: "Old extraction returned")
        let index = VisualCoverIndex(file: file, extract: { url in
            if url == file {
                await old.wait()
                XCTAssertTrue(Task.isCancelled)
                staleReturned.fulfill()
            } else {
                await current.wait()
                XCTAssertFalse(Task.isCancelled)
            }
            return nil
        })
        await index.refresh(["1": .init(url: file, revision: "1")], request: .init())
        await old.waitUntilBlocked()
        let finished = OSAllocatedUnfairLock(initialState: Set<Int>())
        let evens = Set(stride(from: 0, to: 16, by: 2))
        let released = expectation(description: "All dismissed waiters completed")
        released.expectedFulfillmentCount = evens.count
        var waiters = [Task<Void, Never>]()
        for i in 0..<16 {
            if i == 8 {
                let next = VisualCoverIndex.Snapshot(url: file.appendingPathExtension("2"), revision: "2")
                await index.refresh(["1": next], request: .init())
                await current.waitUntilBlocked()
            }
            waiters.append(await index.waitForTest {
                finished.withLock { _ = $0.insert(i) }
                if evens.contains(i) { released.fulfill() }
            })
        }
        await old.open()
        await fulfillment(of: [staleReturned], timeout: 1)
        for i in evens { waiters[i].cancel() }
        await fulfillment(of: [released], timeout: 1)
        XCTAssertEqual(finished.withLock { $0 }, evens)
        let active = await index.isIndexing
        XCTAssertTrue(active)
        await current.open()
        for waiter in waiters { await waiter.value }
        XCTAssertEqual(finished.withLock { $0 }, Set(waiters.indices))
        await index.clear()
    }

    @MainActor func testVisualIndexStopsWhenEnteringPrivateBrowsing() async {
        enableVisualIndex()
        let session = BrowsingSession.shared
        let old = session.isPrivate
        session.isPrivate = false
        defer { session.isPrivate = old }
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".plist")
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let gate = AsyncGate()
        let index = VisualCoverIndex(file: file, extract: { _ in
            let number = attempts.withLock { $0 += 1; return $0 }
            if number == 1 { await gate.wait() }
            return nil
        })
        let covers = ["1": VisualCoverIndex.Snapshot(url: file, revision: "1"),
                      "2": VisualCoverIndex.Snapshot(url: file, revision: "2")]
        await index.refresh(covers, request: .init())
        await gate.waitUntilBlocked()
        session.isPrivate = true
        await gate.open()
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        let active = await index.isIndexing
        XCTAssertFalse(active)
        session.isPrivate = false
        await index.refresh(covers, request: .init())
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 3)
        await index.clear()
    }

    func testVisualIndexRejectsLateSnapshotsAndCancelledRefreshes() async {
        enableVisualIndex()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".plist")
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let index = VisualCoverIndex(file: file, extract: { _ in
            attempts.withLock { $0 += 1 }
            return nil
        })
        let old = VisualCoverIndex.Request()
        let covers = ["1": VisualCoverIndex.Snapshot(url: file, revision: "1")]
        await index.refresh([:], request: .init())
        await index.refresh(covers, request: old)
        await index.finishPendingWork()
        let beforeClear = VisualCoverIndex.Request()
        await index.clear()
        await index.refresh(covers, request: beforeClear)
        await index.finishPendingWork()
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await index.refresh(covers, request: .init())
        }.value
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 0)
        await index.refresh(covers, request: .init())
        await index.finishPendingWork()
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        await index.clear()
    }

    func testVisualIndexSurvivesReloadAndInvalidatesChangedCovers() async throws {
        enableVisualIndex()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "index.plist")
        let url = root.appending(path: "cover.jpg")
        try XCTUnwrap(VisualImage.jpeg(try syntheticCover(), maxSize: 512)).write(to: url)
        guard let feature = try? await GenerateImageFeaturePrintRequest(.revision2).perform(on: url) else {
            throw XCTSkip("Vision feature prints unavailable on this runtime")
        }
        let covers = ["123": VisualCoverIndex.Snapshot(url: url, revision: "1")]
        let first = VisualCoverIndex(file: file)
        await first.refresh(covers, request: .init())
        await first.finishPendingWork()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let restored = VisualCoverIndex(file: file)
        try FileManager.default.removeItem(at: url)
        await restored.refresh(covers, request: .init())
        let hits = await restored.distances(to: feature, covers: covers)
        XCTAssertLessThan(try XCTUnwrap(hits["123"]), 0.001)
        let changed = ["123": VisualCoverIndex.Snapshot(url: url, revision: "2")]
        let stale = await restored.distances(to: feature, covers: changed)
        XCTAssertTrue(stale.isEmpty)
        await restored.refresh([:], request: .init())
        let removed = await restored.distances(to: feature, covers: covers)
        XCTAssertTrue(removed.isEmpty)
        await restored.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testVisualSearchImageLoaderReadsLocalCoverFiles() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EhPandaVisualSearch-\(UUID().uuidString).data")
        let expected = Data("local-cover".utf8)
        try expected.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let data = await GalleryVisualSearchImageLoader.data(
            from: fileURL,
            session: .shared
        )

        XCTAssertEqual(data, expected)
    }

    func testEntityMergeKeepsRecentOrderAndUsesCachedLocalCover() {
        var recent = GalleryEntity(gallery: makeGallery())
        recent.coverURL = URL(string: "https://example.com/remote.webp")
        var cached = recent
        let localCover = FileManager.default.temporaryDirectory
            .appendingPathComponent("cached-cover.webp")
        cached.coverURL = localCover

        let entities = IntentGalleryService.merging(
            primary: [recent],
            cached: [cached]
        )

        XCTAssertEqual(entities.map(\.id), [recent.id])
        XCTAssertEqual(entities.first?.coverURL, localCover)
    }

    func testSpotlightItemHasStableIdentifierAndSearchableMetadata() {
        let entity = GalleryEntity(gallery: makeGallery())

        let item = entity.searchableItem(includesCover: false)

        XCTAssertEqual(
            GalleryEntity.galleryID(fromSpotlightIdentifier: item.uniqueIdentifier),
            entity.id
        )
        XCTAssertEqual(item.domainIdentifier, GalleryEntity.spotlightDomainIdentifier)
        XCTAssertEqual(item.attributeSet.title, entity.title)
        XCTAssertEqual(item.attributeSet.displayName, entity.title)
        XCTAssertTrue(item.attributeSet.keywords?.contains(entity.id) == true)
        XCTAssertNil(item.attributeSet.thumbnailURL)
        XCTAssertEqual(item.expirationDate, .distantFuture)
    }

    func testSpotlightIdentifierRejectsUnrelatedAndEmptyValues() {
        XCTAssertNil(GalleryEntity.galleryID(fromSpotlightIdentifier: "unrelated:123"))
        XCTAssertNil(GalleryEntity.galleryID(fromSpotlightIdentifier: "gallery:"))
        XCTAssertNil(GalleryEntity.galleryID(fromSpotlightIdentifier: "gallery:not-a-number"))
        XCTAssertEqual(
            GalleryEntity.galleryID(fromSpotlightIdentifier: "gallery:12345"),
            "12345"
        )
    }

    @MainActor
    func testPrivateBrowsingSkipsIndexingButStillAllowsTurningOffSpotlight() async {
        let recorder = SystemSearchIndexRecorder()
        let entity = GalleryEntity(gallery: makeGallery())
        let service = makeSystemSearchService(recorder: recorder) { [entity] }
        var setting = Setting()
        setting.enablesSystemContentSearch = true
        let session = BrowsingSession.shared
        let old = session.isPrivate
        defer { session.isPrivate = old }
        session.isPrivate = true
        await service.synchronize(using: setting)
        let snapshot = await recorder.recordedOperations()
        XCTAssertTrue(snapshot.isEmpty)
        setting.enablesSystemContentSearch = false
        await service.synchronize(using: setting)
        let cleared = await recorder.recordedOperations()
        XCTAssertEqual(cleared, [.delete])
    }

    @MainActor
    func testClearingHistoryWhilePrivateDeletesIndexUntilRecordingResumes() async {
        let recorder = SystemSearchIndexRecorder()
        let download = GalleryEntity(gallery: makeGallery())
        let service = makeSystemSearchService(recorder: recorder) { [download] }
        let identifier = GalleryEntity.spotlightIdentifier(for: download.id)
        var setting = Setting()
        setting.enablesSystemContentSearch = true
        let session = BrowsingSession.shared
        let old = session.isPrivate
        defer { session.isPrivate = old }
        session.isPrivate = false
        await service.synchronize(using: setting)
        session.isPrivate = true
        await service.synchronize(using: setting, requiresRemoval: true)
        let cleared = await recorder.recordedOperations()
        XCTAssertEqual(cleared, [.delete, .index([identifier]), .delete])
        session.isPrivate = false
        await service.synchronize(using: setting)
        let restored = await recorder.recordedOperations()
        XCTAssertEqual(restored.last, .index([identifier]))
    }

    @MainActor
    func testPrivateHistoryRemovalRetriesAfterIndexError() async {
        let recorder = SystemSearchIndexRecorder()
        let entity = GalleryEntity(gallery: makeGallery())
        let service = SystemSearchIndexService(
            entityProvider: { [entity] _ in [entity] },
            indexClient: .init(
                isAvailable: { true },
                deleteGalleryItems: {
                    await recorder.recordDelete()
                    if await recorder.recordedOperations().count == 3 {
                        throw CocoaError(.fileWriteUnknown)
                    }
                },
                indexItems: { await recorder.recordIndex($0) }
            )
        )
        var setting = Setting()
        setting.enablesSystemContentSearch = true
        let session = BrowsingSession.shared
        let old = session.isPrivate
        defer { session.isPrivate = old }
        session.isPrivate = false
        await service.synchronize(using: setting)
        session.isPrivate = true
        await service.synchronize(using: setting, requiresRemoval: true)
        let failed = await recorder.recordedOperations()
        XCTAssertEqual(failed.count, 3)
        await service.synchronize(using: setting)
        await service.synchronize(using: setting)
        let retried = await recorder.recordedOperations()
        let index = SystemSearchIndexRecorder.Operation.index([GalleryEntity.spotlightIdentifier(for: entity.id)])
        XCTAssertEqual(retried, [.delete, index, .delete, .delete])
        session.isPrivate = false
        await service.synchronize(using: setting)
        let restored = await recorder.recordedOperations()
        XCTAssertEqual(restored, [.delete, index, .delete, .delete, index])
    }

    @MainActor
    func testHidingCoversWhilePrivateWithdrawsThumbnailsUntilRecordingResumes() async {
        let recorder = SystemSearchIndexRecorder()
        var entity = GalleryEntity(gallery: makeGallery())
        let cover = URL(fileURLWithPath: "/synthetic/cover.jpg")
        entity.coverURL = cover
        let thumbnails = OSAllocatedUnfairLock(initialState: [URL?]())
        let service = SystemSearchIndexService(
            entityProvider: { [entity] _ in
                XCTAssertNotNil(BrowsingSession.recordingID)
                return [entity]
            },
            indexClient: .init(
                isAvailable: { true },
                deleteGalleryItems: { await recorder.recordDelete() },
                indexItems: { items in
                    thumbnails.withLock { $0.append(items.first?.attributeSet.thumbnailURL) }
                    await recorder.recordIndex(items)
                }
            )
        )
        var setting = Setting()
        setting.enablesSystemContentSearch = true
        setting.displaysCoversInSystemSearch = true
        let session = BrowsingSession.shared
        let old = session.isPrivate
        defer { session.isPrivate = old }
        session.isPrivate = false
        await service.synchronize(using: setting)
        session.isPrivate = true
        await service.synchronize(using: setting)
        let unchanged = await recorder.recordedOperations()
        XCTAssertEqual(unchanged.count, 2)
        setting.displaysCoversInSystemSearch = false
        await service.synchronize(using: setting)
        await service.synchronize(using: setting)
        let cleared = await recorder.recordedOperations()
        XCTAssertEqual(cleared, [.delete, .index([GalleryEntity.spotlightIdentifier(for: entity.id)]), .delete])
        XCTAssertEqual(thumbnails.withLock { $0 }, [cover])
        session.isPrivate = false
        await service.synchronize(using: setting)
        let restored = await recorder.recordedOperations()
        XCTAssertEqual(restored.count, 4)
        XCTAssertEqual(thumbnails.withLock { $0 }, [cover, nil])
    }

    @MainActor
    func testSpotlightWithdrawalSurvivesUnavailabilityAndReenableInPrivateMode() async {
        let recorder = SystemSearchIndexRecorder()
        let available = OSAllocatedUnfairLock(initialState: false)
        let service = SystemSearchIndexService(
            entityProvider: { _ in XCTFail("Private refresh should not fetch titles"); return [] },
            indexClient: .init(
                isAvailable: { available.withLock { $0 } },
                deleteGalleryItems: { await recorder.recordDelete() },
                indexItems: { _ in XCTFail("Private refresh should not index titles") }
            )
        )
        let session = BrowsingSession.shared
        let old = session.isPrivate
        defer { session.isPrivate = old }
        session.isPrivate = true
        var setting = Setting()
        await service.synchronize(using: setting)
        let unavailable = await recorder.recordedOperations()
        XCTAssertTrue(unavailable.isEmpty)
        available.withLock { $0 = true }
        setting.enablesSystemContentSearch = true
        await service.synchronize(using: setting)
        await service.synchronize(using: setting)
        let retried = await recorder.recordedOperations()
        XCTAssertEqual(retried, [.delete])
    }

    @MainActor
    func testSpotlightSynchronizationSkipsUnchangedSnapshots() async {
        let recorder = SystemSearchIndexRecorder()
        let entity = GalleryEntity(gallery: makeGallery())
        let service = makeSystemSearchService(recorder: recorder) { [entity] in
            [entity]
        }
        var setting = Setting()
        setting.enablesSystemContentSearch = true

        await service.synchronize(using: setting)
        await service.synchronize(using: setting)

        let operations = await recorder.recordedOperations()
        XCTAssertEqual(operations, [
            .delete,
            .index([GalleryEntity.spotlightIdentifier(for: entity.id)])
        ])
    }

    @MainActor
    func testDisablingSpotlightWinsOverInFlightEnableSynchronization() async throws {
        let recorder = SystemSearchIndexRecorder()
        let gate = AsyncGate()
        let entity = GalleryEntity(gallery: makeGallery())
        let service = makeSystemSearchService(recorder: recorder) {
            await gate.wait()
            return [entity]
        }
        var enabledSetting = Setting()
        enabledSetting.enablesSystemContentSearch = true
        var disabledSetting = enabledSetting
        disabledSetting.enablesSystemContentSearch = false

        let enabling = Task { await service.synchronize(using: enabledSetting) }
        await gate.waitUntilBlocked()
        let disabling = Task { await service.synchronize(using: disabledSetting) }
        try await Task.sleep(for: .milliseconds(30))
        await gate.open()
        await enabling.value
        await disabling.value

        let operations = await recorder.recordedOperations()
        XCTAssertEqual(operations.last, .delete)
    }

    @MainActor
    func testDisablingSpotlightDuringDeletionSkipsStaleIndexWrite() async throws {
        let deleteGate = AsyncGate()
        let recorder = SystemSearchIndexRecorder(firstDeleteGate: deleteGate)
        let entity = GalleryEntity(gallery: makeGallery())
        let service = makeSystemSearchService(recorder: recorder) { [entity] in
            [entity]
        }
        var enabledSetting = Setting()
        enabledSetting.enablesSystemContentSearch = true
        var disabledSetting = enabledSetting
        disabledSetting.enablesSystemContentSearch = false

        let enabling = Task { await service.synchronize(using: enabledSetting) }
        await deleteGate.waitUntilBlocked()
        let disabling = Task { await service.synchronize(using: disabledSetting) }
        try await Task.sleep(for: .milliseconds(30))
        await deleteGate.open()
        await enabling.value
        await disabling.value

        let operations = await recorder.recordedOperations()
        // The completed delete already covers the pending disable. No write intervened.
        XCTAssertEqual(operations, [.delete])
    }

    @MainActor
    func testSpotlightPartialWriteRequiresFreshRemovalOnDisable() async {
        let recorder = SystemSearchIndexRecorder()
        let entity = GalleryEntity(gallery: makeGallery())
        let service = SystemSearchIndexService(
            entityProvider: { [entity] _ in [entity] },
            indexClient: .init(
                isAvailable: { true },
                deleteGalleryItems: { await recorder.recordDelete() },
                indexItems: { items in
                    await recorder.recordIndex(items)
                    throw CocoaError(.fileWriteUnknown)
                }
            )
        )
        var setting = Setting()
        setting.enablesSystemContentSearch = true
        await service.synchronize(using: setting)
        setting.enablesSystemContentSearch = false
        await service.synchronize(using: setting)
        await service.synchronize(using: setting)
        let operations = await recorder.recordedOperations()
        XCTAssertEqual(operations, [.delete, .index([GalleryEntity.spotlightIdentifier(for: entity.id)]), .delete])
    }

    @MainActor
    func testSpotlightRestoresOriginalSnapshotAfterInterruptedCoverChange() async throws {
        let recorder = SystemSearchIndexRecorder()
        let gate = AsyncGate()
        let entity = GalleryEntity(gallery: makeGallery())
        let service = SystemSearchIndexService(
            entityProvider: { [entity] _ in [entity] },
            indexClient: .init(
                isAvailable: { true },
                deleteGalleryItems: {
                    await recorder.recordDelete()
                    if await recorder.recordedOperations().count == 3 { await gate.wait() }
                },
                indexItems: { await recorder.recordIndex($0) }
            )
        )
        var original = Setting()
        original.enablesSystemContentSearch = true
        var withCovers = original
        withCovers.displaysCoversInSystemSearch = true
        await service.synchronize(using: original)
        let changing = Task { await service.synchronize(using: withCovers) }
        await gate.waitUntilBlocked()
        let restoring = Task { await service.synchronize(using: original) }
        try await Task.sleep(for: .milliseconds(30))
        await gate.open()
        await changing.value
        await restoring.value
        let operations = await recorder.recordedOperations()
        XCTAssertEqual(operations.last, .index([GalleryEntity.spotlightIdentifier(for: entity.id)]))
    }

    func testSpotlightIndexStoresAndReturnsSearchableItem() async throws {
        guard CSSearchableIndex.isIndexingAvailable() else {
            throw XCTSkip("Spotlight indexing is unavailable.")
        }

        let token = "EhPandaSpotlight\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let gallery = Gallery(
            gid: token,
            token: "",
            title: token,
            rating: 0,
            tags: [],
            category: .manga,
            uploader: "Spotlight Test",
            pageCount: 1,
            postedDate: .now,
            coverURL: nil,
            galleryURL: nil
        )
        let item = GalleryEntity(gallery: gallery).searchableItem(includesCover: false)
        let index = CSSearchableIndex.default()

        try await index.indexSearchableItems([item])
        do {
            let results = try await spotlightItems(
                matching: "title == \"\(token)\"c"
            )
            XCTAssertTrue(results.contains { $0.uniqueIdentifier == item.uniqueIdentifier })
        } catch {
            try? await index.deleteSearchableItems(withIdentifiers: [item.uniqueIdentifier])
            throw error
        }
        try await index.deleteSearchableItems(withIdentifiers: [item.uniqueIdentifier])
    }

    private func spotlightItems(matching queryString: String) async throws -> [CSSearchableItem] {
        try await withCheckedThrowingContinuation { continuation in
            let query = CSSearchQuery(queryString: queryString, queryContext: nil)
            var items = [CSSearchableItem]()
            query.foundItemsHandler = { items.append(contentsOf: $0) }
            query.completionHandler = { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: items)
                }
            }
            query.start()
        }
    }

    private func makeSystemSearchService(
        recorder: SystemSearchIndexRecorder,
        entityProvider: @escaping @Sendable () async -> [GalleryEntity]
    ) -> SystemSearchIndexService {
        SystemSearchIndexService(
            entityProvider: { _ in await entityProvider() },
            indexClient: .init(
                isAvailable: { true },
                deleteGalleryItems: { await recorder.recordDelete() },
                indexItems: { await recorder.recordIndex($0) }
            )
        )
    }

    private func makeGallery(
        gid: String = "12345",
        title: String = "App Intents Test Gallery"
    ) -> Gallery {
        Gallery(
            gid: gid,
            token: "",
            title: title,
            rating: 0,
            tags: [],
            category: .manga,
            uploader: "Test Uploader",
            pageCount: 10,
            postedDate: .now,
            coverURL: nil,
            galleryURL: nil
        )
    }
}

private extension VisualCoverIndex {
    // Enter the wait on the index actor before the test cancels or replaces the work.
    func waitForTest(_ completion: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.immediate {
            await self.finishPendingWork()
            completion()
        }
    }
}

private extension VisualUploadCache {
    func joinForTest(_ key: Key) -> Task<VisualRemoteMatches, Never> {
        Task.immediate {
            await self.matches(for: key) {
                XCTFail("A second waiter started another upload")
                return .init(failed: true)
            }
        }
    }
}

// Intercept every request in the test session. Give concurrent callers time to
// overlap, and respond with a known gallery without contacting a site.
private final class VisualUploadProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var count = 0
    static var uploads: Int { lock.withLock { count } }
    static func reset() { lock.withLock { count = 0 } }
    private var reply: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard request.httpMethod == "POST",
              let url = URL(string: "/?f_shash=fixture", relativeTo: AppUtil.galleryHost.url),
              let response = HTTPURLResponse(url: url.absoluteURL, statusCode: 200,
                                             httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.withLock { Self.count += 1 }
        reply = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: AppIntentsTests.visualFixture)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { reply?.cancel() }
}

private actor SystemSearchIndexRecorder {
    enum Operation: Equatable {
        case delete
        case index([String])
    }

    private var operations = [Operation]()
    private let firstDeleteGate: AsyncGate?
    private var hasBlockedDelete = false

    init(firstDeleteGate: AsyncGate? = nil) {
        self.firstDeleteGate = firstDeleteGate
    }

    func recordDelete() async {
        operations.append(.delete)
        if !hasBlockedDelete, let firstDeleteGate {
            hasBlockedDelete = true
            await firstDeleteGate.wait()
        }
    }

    func recordIndex(_ items: [CSSearchableItem]) {
        operations.append(.index(items.map(\.uniqueIdentifier)))
    }

    func recordedOperations() -> [Operation] {
        operations
    }
}

private actor AsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilBlocked() async {
        while continuation == nil {
            await Task.yield()
        }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}
