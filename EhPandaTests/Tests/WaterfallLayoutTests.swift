//
//  WaterfallLayoutTests.swift
//  EhPandaTests
//

import UIKit
import Combine
import SwiftUI
import XCTest
import ComposableArchitecture
import Kanna
@testable import EhPanda

private let waterfallTestWidth: CGFloat = 390

extension XCTestCase {
    @MainActor
    func activeWindow() async throws -> UIWindow {
        func current() -> UIWindow? {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?.keyWindow
        }
        // When the suite runs alone, XCTest may start before the scene becomes active.
        for _ in 0..<200 {
            if let window = current() { return window }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(current(), "No active test window")
    }
}

final class WaterfallLayoutTests: XCTestCase {
    @MainActor
    func testRootTitlesAfterScrollingAndSwitchingTabs() async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.rootViewController = previous
            defaults.removePersistentDomain(forName: suite)
        }
        let books = (1...64).map { index in
            Gallery(gid: "layout-\(index)", token: "test", title: "Gallery \(index)", rating: 4,
                    tags: [], category: .manga, pageCount: 20, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
        }
        let layouts: [([AppNavigationItem], ListDisplayMode)] = [
            ([.home, .popular, .history, .search], .waterfall),
            ([.popular, .favorites, .watched, .search], .covers),
            ([.popular, .history, .cache, .search], .detail)
        ]
        for (tabs, mode) in layouts {
            var state = AppReducer.State()
            state.settingState.setting.tabBarItems = tabs
            state.settingState.setting.listDisplayMode = mode
            state.tabBarState.tabBarItemType = tabs[0]
            state.homeState.popularState.galleries = books
            state.homeState.historyState.galleries = books
            state.homeState.watchedState.galleries = books
            state.homeState.popularState.filter.minimumRating = 3
            state.homeState.frontpageGalleries = Array(books.prefix(20))
            state.homeState.popularGalleries = Array(books.prefix(10))
            state.favoritesState.replaceGalleries(index: -1, page: .init(), galleries: books)
            let store = Store(initialState: state) {
                Reduce<AppReducer.State, AppReducer.Action> { state, action in
                    if case .tabBar(.setTabBarItemType(let tab)) = action {
                        state.tabBarState.tabBarItemType = tab
                    }
                    if case .more(.setNavigation(let route)) = action {
                        state.moreState.route = route
                    }
                    return .none
                }
            }
            let host = UIHostingController(rootView: TabBarView(store: store)
                .defaultAppStorage(defaults).environment(\.windowSize, window.bounds.size))
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(750))
            let regular = DeviceUtil.isPad && host.traitCollection.horizontalSizeClass == .regular
            func visible<T: UIView>(_ type: T.Type, in root: UIView, where matches: (T) -> Bool) -> T? {
                guard !root.isHidden, root.alpha > 0.01, root.window === window else { return nil }
                if let view = root as? T, matches(view) { return view }
                for child in root.subviews.reversed() {
                    if let found = visible(type, in: child, where: matches) { return found }
                }
                return nil
            }
            func checkTitle(_ item: AppNavigationItem, large: Bool) throws -> UINavigationBar {
                let bar = try XCTUnwrap(visible(UINavigationBar.self, in: host.view) {
                    $0.topItem?.title == item.title
                }, "\(item) \(mode)")
                let title = visible(UILabel.self, in: host.view) { view in
                    view.text == item.title && view.font.pointSize > 14
                        && view.convert(view.bounds, to: window).midY < bar.convert(bar.bounds, to: window).maxY
                        && view.convert(view.bounds, to: window).midY > 0
                }
                let fontSize = try XCTUnwrap(title, "\(item) \(mode)").font.pointSize
                XCTAssertEqual(fontSize > 24, large, "\(item) \(mode)")
                XCTAssertEqual(bar.topItem?.largeTitleDisplayMode, large ? .always : .never, "\(item) \(mode)")
                return bar
            }
            let destinations = tabs + (DeviceUtil.isPad ? [.setting] : [.more])
            for item in destinations {
                store.send(.tabBar(.setTabBarItemType(item)))
                try await Task.sleep(for: .milliseconds(600))
                let bar = try checkTitle(item, large: !regular)
                let expanded = bar.bounds.height
                if item == .popular || item == .history {
                    let list = try XCTUnwrap(visible(UICollectionView.self, in: host.view) {
                        $0.bounds.height > 180 && $0.contentSize.height > $0.bounds.height
                    })
                    let first = try XCTUnwrap(list.cellForItem(at: IndexPath(item: 0, section: 0)))
                    let field = visible(UISearchTextField.self, in: host.view) { _ in true }
                    if let field {
                        let gap = first.convert(first.bounds, to: window).minY - field.convert(field.bounds, to: window).maxY
                        XCTAssertGreaterThanOrEqual(gap, item == .popular ? 40 : -1, "\(item) \(mode)")
                    }
                    let initial = list.contentOffset
                    list.setContentOffset(CGPoint(x: 0, y: initial.y + 330), animated: true)
                    try await Task.sleep(for: .milliseconds(700))
                    if regular {
                        XCTAssertEqual(bar.bounds.height, expanded, accuracy: 1, "\(item) \(mode)")
                    } else {
                        XCTAssertLessThan(bar.bounds.height, expanded, "\(item) \(mode)")
                    }
                    let position = list.contentOffset
                    store.send(.tabBar(.setTabBarItemType(.search)))
                    try await Task.sleep(for: .milliseconds(550))
                    _ = try checkTitle(.search, large: !regular)
                    store.send(.tabBar(.setTabBarItemType(item)))
                    try await Task.sleep(for: .milliseconds(550))
                    XCTAssertEqual(position.y, list.contentOffset.y, accuracy: 1, "\(item) \(mode)")
                    list.setContentOffset(initial, animated: true)
                    try await Task.sleep(for: .milliseconds(700))
                    XCTAssertEqual(bar.bounds.height, expanded, accuracy: 1, "\(item) \(mode)")
                }
            }
            if !DeviceUtil.isPad {
                store.send(.more(.setNavigation(.setting)))
                try await Task.sleep(for: .milliseconds(700))
                _ = try checkTitle(.setting, large: false)
            }
        }
    }

    @MainActor
    func testFavoritesToolbarProvidesTitlesForOverflow() async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        defer { window.rootViewController = previous }
        let store = Store(initialState: FavoritesReducer.State()) {
            Reduce<FavoritesReducer.State, FavoritesReducer.Action> { _, _ in .none }
        }
        let host = UIHostingController(rootView: TabView(selection: .constant(2)) {
            Tab("Home", systemImage: "house", value: 0) { Color.clear }
            Tab("Search", systemImage: "magnifyingglass", value: 1) { Color.clear }
            Tab("Favorites", systemImage: "heart", value: 2) {
                FavoritesView(store: store, user: .init(), setting: .constant(.init()),
                              blurRadius: 0, tagTranslator: .init())
            }
            Tab("Library", systemImage: "books.vertical", value: 3) { Color.clear }
            Tab("Settings", systemImage: "gear", value: 4) { Color.clear }
        }
        .tabViewStyle(.sidebarAdaptable)
        .defaultAdaptableTabBarPlacement(.tabBar))
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        try await Task.sleep(for: .milliseconds(700))
        let bar = try XCTUnwrap(findSubview(UINavigationBar.self, in: host.view))
        let item = try XCTUnwrap(bar.topItem)
        let buttons = item.trailingItemGroups.flatMap(\.barButtonItems)
        // Ask UIKit to resolve the same deferred menu elements used in the compact toolbar.
        let overflow = UIButton(type: .system)
        overflow.frame = CGRect(x: window.bounds.width - 64, y: 100, width: 44, height: 44)
        overflow.menu = UIMenu(children: buttons.compactMap(\.menuRepresentation))
        overflow.showsMenuAsPrimaryAction = true
        root.view.addSubview(overflow)
        defer {
            overflow.contextMenuInteraction?.dismissMenu()
            overflow.removeFromSuperview()
        }
        root.view.layoutIfNeeded()
        overflow.performPrimaryAction()
        try await Task.sleep(for: .milliseconds(1200))
        var titles = [String]()
        overflow.contextMenuInteraction?.updateVisibleMenu { menu in
            titles = menu.children.map(\.title)
            return menu
        }
        let windows = try XCTUnwrap(window.windowScene).windows.filter { !$0.isHidden }
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            for layer in windows { layer.drawHierarchy(in: layer.bounds, afterScreenUpdates: true) }
        })
        attachment.name = "3.0 FavoritesToolbar"
        attachment.lifetime = .keepAlways
        add(attachment)
        for title in [L10n.Localizable.ToolbarItem.Button.favoriteCategory,
                      L10n.Localizable.Books.sort, L10n.Localizable.ToolbarItem.Button.more] {
            XCTAssertTrue(titles.contains(title), "Missing \(title) in \(titles)")
        }
    }

    @Observable final class VisualNavigation {
        var path = [Int]()
        var title = "Recognized"
        var submitted = [String]()
    }

    private struct VisualNavigationFixture: View {
        @Bindable var navigation: VisualNavigation
        let scope = VisualSearchScope(site: .ehentai, allowedSite: nil, isPrivate: false)

        var body: some View {
            NavigationStack(path: $navigation.path) {
                VisualResultsView(
                    results: .init(ids: [], query: navigation.title, scope: scope),
                    user: .init(), setting: .constant(Setting()), blurRadius: 0,
                    tagTranslator: .init(), search: { navigation.submitted.append($0) }
                )
                .navigationDestination(for: Int.self) { _ in Text("Detail") }
            }
        }
    }

    @MainActor
    func testVisualSearchEditedQuerySurvivesReturnButNotReplacement() async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        let navigation = VisualNavigation()
        let host = UIHostingController(rootView: VisualNavigationFixture(navigation: navigation))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.endEditing(true)
            window.rootViewController = previous
        }
        try await Task.sleep(for: .milliseconds(600))
        try await correctVisualQuery(in: host)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(navigation.submitted, ["Corrected"])
        XCTAssertEqual(findSearchController(in: host)?.searchBar.text, "Corrected")
        navigation.path = [1]
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(findSubview(UINavigationBar.self, in: host.view)?.items?.count, 2)
        navigation.path = []
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(findSearchController(in: host)?.searchBar.text, "Corrected")
        navigation.title = "Replacement"
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(findSearchController(in: host)?.searchBar.text, "Replacement")
        XCTAssertEqual(navigation.submitted, ["Corrected"])
    }

    @MainActor
    private func correctVisualQuery(in host: UIViewController) async throws {
        let search = try XCTUnwrap(findSearchController(in: host))
        let field = search.searchBar.searchTextField
        XCTAssertEqual(field.text, "Recognized")
        if field.window == nil {
            search.isActive = true
            for _ in 0..<30 where field.window == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTAssertTrue(field.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(400))
        field.selectAll(nil)
        field.insertText("Corrected")
        try await Task.sleep(for: .milliseconds(200))
        field.insertText("\n")
    }

    @MainActor
    func testOpenVisualRouteExpiresAcrossPrivacyAndPermissionChanges() async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        let session = BrowsingSession.shared
        let original = session.isPrivate
        let keys = ["appIntent.enablesVisualSearch", "appIntent.visualUploadHost"]
        let values = keys.map { UserDefaults.standard.object(forKey: $0) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.endEditing(true)
            window.rootViewController = previous
            session.isPrivate = original
            for (key, value) in zip(keys, values) { UserDefaults.standard.set(value, forKey: key) }
            defaults.removePersistentDomain(forName: suite)
        }
        session.isPrivate = false
        var setting = Setting()
        setting.galleryHost = AppUtil.galleryHost
        setting.enablesVisualSearch = true
        setting.visualUploadHost = setting.galleryHost
        AppIntentPreferences.update(using: setting)
        var state = AppReducer.State()
        state.settingState.hasLoadedInitialSetting = true
        state.settingState.setting = setting
        state.tabBarState.tabBarItemType = .search
        state.searchRootState.keyword = "Draft"
        let reducer = AppReducer()
        let store = Store(initialState: state) {
            Reduce<AppReducer.State, AppReducer.Action> { state, action in
                switch action {
                case .syncSystemSearchIndex, .onScenePhaseChange, .consumePendingIntentRoute,
                     .searchRoot(.fetchDatabaseInfos), .searchRoot(.fetchHistoryGalleries): return .none
                case .searchRoot(.search(.fetchGalleries)):
                    XCTFail("A scope change must never submit the old OCR text")
                    return .none
                default: return reducer._reduce(into: &state, action: action)
                }
            }
        } withDependencies: {
            $0.deviceClient = .live
            $0.hapticsClient = .noop
            $0.databaseClient = .noop
        }
        let host = UIHostingController(rootView: TabBarView(store: store)
            .defaultAppStorage(defaults).environment(\.windowSize, window.bounds.size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(550))
        for pass in 0..<3 {
            let result = VisualSearchResults(ids: [], query: "Recognized", scope: AppIntentPreferences.visualSearchScope)
            await store.send(.handleIntentRoute(.visual(result))).finish()
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertEqual(store.searchRootState.route, .visual(result))
            XCTAssertEqual(findSearchController(in: host)?.searchBar.text, result.query)
            if pass < 2 {
                session.isPrivate.toggle()
            } else {
                let previous = setting
                setting.visualUploadHost = nil
                AppIntentPreferences.update(using: setting)
                store.send(.settingChanged(.init(before: previous, after: setting)))
            }
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertNil(store.searchRootState.route)
            XCTAssertNotEqual(findSearchController(in: host)?.searchBar.text, result.query)
            XCTAssertEqual(store.searchRootState.keyword, "Draft")
            XCTAssertEqual(store.tabBarState.tabBarItemType, .search)
        }
    }

    @MainActor
    func testVisualResultsReplaceSearchAndAcceptANewQuery() async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        let key = "appIntent.enablesVisualSearch"
        let previousAccess = UserDefaults.standard.object(forKey: key)
        defer {
            window.endEditing(true)
            window.rootViewController = previous
            UserDefaults.standard.set(previousAccess, forKey: key)
        }
        let reducer = AppReducer()
        var requests = [String]()
        let app = Store(initialState: AppReducer.State()) {
            Reduce<AppReducer.State, AppReducer.Action> { state, action in
                switch action {
                case .searchRoot(.fetchDatabaseInfos), .searchRoot(.fetchHistoryGalleries):
                    return .none
                case .searchRoot(.search(.fetchGalleries(let query))):
                    requests.append(query ?? "")
                    state.searchRootState.searchState.lastKeyword = query ?? ""
                    return .none
                default:
                    return reducer._reduce(into: &state, action: action)
                }
            }
        } withDependencies: {
            $0.deviceClient = .live
            $0.hapticsClient = .noop
        }
        let store = app.scope(state: \.searchRootState, action: \.searchRoot)
        let host = UIHostingController(rootView: SearchRootView(
            store: store, user: .init(), setting: .constant(.init()), blurRadius: 0, tagTranslator: .init()
        ))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(550))
        let nav = try XCTUnwrap(findSubview(UINavigationBar.self, in: host.view))
        store.send(.submitSearch("First"))
        store.send(.search(.binding(.set(\.results.sort, .pages))))
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(store.searchState.results.sort, .pages)
        XCTAssertEqual(nav.items?.count, 2)
        UserDefaults.standard.set(true, forKey: key)
        let results = VisualSearchResults(ids: [], query: "Recognized", scope: AppIntentPreferences.visualSearchScope)
        await app.send(.handleIntentRoute(.visual(results))).finish()
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(store.route, .visual(results))
        XCTAssertEqual(nav.items?.count, 2)
        XCTAssertEqual(requests, ["First"])
        try await correctVisualQuery(in: host)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(store.route, .search)
        XCTAssertEqual(nav.items?.count, 2)
        XCTAssertEqual(requests, ["First", "Corrected"])
        XCTAssertEqual(store.searchState.lastKeyword, "Corrected")
        XCTAssertEqual(store.searchState.results.sort, .site)
    }

    @MainActor
    func testSearchRootRefreshesOnceOnReturnFromEachDestination() async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        let reducer = SearchRootReducer()
        var reads = [String]()
        var resets = 0
        let store = Store(initialState: SearchRootReducer.State()) {
            Reduce<SearchRootReducer.State, SearchRootReducer.Action> { state, action in
                switch action {
                case .fetchDatabaseInfos:
                    reads.append("preferences")
                    return .none
                case .fetchHistoryGalleries:
                    reads.append("recent")
                    return .none
                case .resetSubStates:
                    resets += 1
                case .history(.fetchGalleries), .quickSearch(.fetchQuickSearchWords):
                    return .none
                default:
                    break
                }
                let effect = reducer._reduce(into: &state, action: action)
                if case .search(.fetchGalleries) = action { return .none }
                return effect
            }
        } withDependencies: {
            $0.databaseClient = .noop
            $0.hapticsClient = .noop
        }
        let host = UIHostingController(rootView: SearchRootView(
            store: store, user: .init(), setting: .constant(.init()), blurRadius: 0, tagTranslator: .init()
        ))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.endEditing(true)
            window.rootViewController = previous
        }
        try await Task.sleep(for: .milliseconds(550))
        let nav = try XCTUnwrap(findSubview(UINavigationBar.self, in: host.view))
        let initialReads = ["preferences", "recent"]
        XCTAssertEqual(reads.sorted(), initialReads)
        let scope = VisualSearchScope(site: .ehentai, allowedSite: nil, isPrivate: false)
        let destinations: [SearchRootReducer.Route] = [
            .search, .history, .visual(.init(ids: [], query: "Example", scope: scope)), .quickSearch(), .filters()
        ]
        for destination in destinations {
            reads.removeAll()
            resets = 0
            if destination == .search {
                store.send(.submitSearch("Title"))
            } else {
                store.send(.setNavigation(destination))
            }
            let sheet: Bool
            switch destination {
            case .quickSearch, .filters: sheet = true
            default: sheet = false
            }
            try await Task.sleep(for: .milliseconds(650))
            for _ in 0..<50 where sheet && (host.presentedViewController == nil
                || host.presentedViewController?.isBeingPresented == true) {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(store.route, destination)
            XCTAssertEqual(host.presentedViewController != nil, sheet)
            XCTAssertEqual(nav.items?.count, sheet ? 1 : 2)
            XCTAssertTrue(reads.isEmpty)
            store.send(.setNavigation(nil))
            try await Task.sleep(for: .milliseconds(700))
            for _ in 0..<50 where host.presentedViewController != nil || nav.items?.count != 1 {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertNil(store.route)
            XCTAssertEqual(nav.items?.count, 1)
            XCTAssertNil(host.presentedViewController)
            XCTAssertEqual(resets, 1, "\(destination)")
            XCTAssertEqual(reads.sorted(), initialReads, "\(destination)")
        }
        reads.removeAll()
        resets = 0
        await store.send(.setNavigation(nil)).finish()
        XCTAssertEqual(resets, 0)
        XCTAssertTrue(reads.isEmpty)
    }

    @MainActor
    func testSearchRootRefreshFollowsVisibilityAndDetailDismissalInEitherOrder() async {
        let reducer = SearchRootReducer()
        var preferences = 0
        var recent = 0
        var cleanups = 0
        let store = Store(initialState: SearchRootReducer.State()) {
            Reduce<SearchRootReducer.State, SearchRootReducer.Action> { state, action in
                switch action {
                case .fetchDatabaseInfos: preferences += 1
                case .fetchHistoryGalleries: recent += 1
                case .resetSubStates:
                    cleanups += 1
                    return reducer._reduce(into: &state, action: action)
                default: return reducer._reduce(into: &state, action: action)
                }
                return .none
            }
        }
        // Start directly on a detail. A sheet keeps its underlying root visible.
        store.send(.setNavigation(.detail("1")))
        store.send(.setRootVisible(true))
        XCTAssertEqual(recent, 0)
        store.send(.setNavigation(nil))
        store.send(.setNavigation(nil))
        XCTAssertEqual(recent, 1)
        XCTAssertEqual(cleanups, 1)
        // A phone push can pop before the root appears or after an interactive back gesture begins.
        for appearsFirst in [false, true] {
            let count = recent
            store.send(.setNavigation(.detail("2")))
            store.send(.setRootVisible(false))
            if appearsFirst { store.send(.setRootVisible(true)) }
            store.send(.binding(.set(\.route, nil)))
            XCTAssertEqual(recent, count + (appearsFirst ? 1 : 0))
            store.send(.setRootVisible(true))
            XCTAssertEqual(recent, count + 1)
            XCTAssertEqual(preferences, recent)
        }
        XCTAssertEqual(cleanups, 3)
        store.send(.setRootVisible(false))
        store.send(.setRootVisible(true))
        XCTAssertEqual(recent, 4)
        XCTAssertEqual(preferences, 4)
        XCTAssertEqual(cleanups, 3)
    }

    @MainActor
    func testSearchRootSubmitsCompletedTag() async throws {
        try await checkSearchSubmission(tags: ["中文"], expected: "Title l:chinese$")
    }

    @MainActor
    func testSearchRootSubmitsMultipleTagsWithExistingHistory() async throws {
        try await checkSearchSubmission(
            tags: ["中文", "画师"], expected: #"Title l:chinese$ a:"first artist$""#, history: ["Previous"]
        )
    }

    @MainActor
    func testSearchRootSubmitsPlainTextAfterClearingTag() async throws {
        try await checkSearchSubmission(tags: [], expected: "Title", clearFirst: true)
    }

    @MainActor
    private func checkSearchSubmission(
        tags: [String], expected: String, history: [String] = [], clearFirst: Bool = false
    ) async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        var setting = Setting()
        setting.showsTagsSearchSuggestion = true
        setting.enablesTagsExtension = true
        let translator = TagTranslator(translations: [
            "languagechinese": TagTranslation(namespace: .language, key: "chinese", value: "中文"),
            "artistfirst artist": TagTranslation(namespace: .artist, key: "first artist", value: "画师")
        ])
        var initial = SearchRootReducer.State()
        initial.historyKeywords = history
        let reducer = SearchRootReducer()
        let store = Store(initialState: initial) {
            Reduce<SearchRootReducer.State, SearchRootReducer.Action> { state, action in
                // Exercise the real state changes but don't run the database or network effects.
                let effect = reducer._reduce(into: &state, action: action)
                switch action {
                case .fetchDatabaseInfos, .fetchHistoryGalleries, .search(.fetchGalleries):
                    return .none
                default:
                    return effect
                }
            }
        } withDependencies: {
            $0.databaseClient = .noop
        }
        let host = UIHostingController(rootView: SearchRootView(
            store: store, user: .init(), setting: .constant(setting),
            blurRadius: 0, tagTranslator: translator
        ))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.endEditing(true)
            window.rootViewController = previous
        }
        try await Task.sleep(for: .milliseconds(600))
        let search = try XCTUnwrap(findSearchController(in: host))
        let field = search.searchBar.searchTextField
        XCTAssertTrue(field.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(500))
        func complete(_ tag: String) async throws {
            field.insertText(" " + tag)
            try await Task.sleep(for: .milliseconds(200))
            let suggestion = try XCTUnwrap(TagSuggestionEngine.suggestions(
                for: store.keyword, translations: translator.translations
            ).first)
            let completion = TagSuggestionEngine.completing(store.keyword, with: suggestion)
            store.send(.binding(.set(\.keyword, completion)))
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(field.text, completion)
            XCTAssertTrue(field.isFirstResponder)
            XCTAssertNil(store.route)
            XCTAssertEqual(store.searchState.requestRevision, 0)
        }
        if clearFirst {
            field.insertText("Discard")
            try await complete("中文")
            field.selectAll(nil)
            field.deleteBackward()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(store.keyword, "")
            XCTAssertNil(store.route)
            XCTAssertEqual(store.historyKeywords, history)
        }
        field.insertText("Title")
        for tag in tags {
            try await complete(tag)
        }
        XCTAssertEqual(field.text, tags.isEmpty ? expected : expected + " ")
        field.insertText("\n")
        try await Task.sleep(for: .milliseconds(900))
        let nav = try XCTUnwrap(findSubview(UINavigationBar.self, in: host.view))
        XCTAssertEqual(nav.items?.count, 2)
        XCTAssertFalse(search.isActive)
        XCTAssertFalse(field.isFirstResponder)
        XCTAssertEqual(nav.topItem?.title, expected)
        XCTAssertEqual(store.route, .search)
        XCTAssertEqual(store.searchState.lastKeyword, expected)
        XCTAssertEqual(store.searchState.requestRevision, 1)
        XCTAssertEqual(store.historyKeywords, history + [expected])
    }

    @MainActor
    func testFavoritesPullToRefreshKeepsFirstRow() async throws {
        for mode in [ListDisplayMode.covers, .waterfall] {
            try await checkFavoritesRefresh(mode)
        }
    }

    @MainActor
    private func checkFavoritesRefresh(_ mode: ListDisplayMode) async throws {
        let window = try await activeWindow()
        let previous = window.rootViewController
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(1, forKey: "gallery.columnOffset")
        defer {
            window.rootViewController = previous
            defaults.removePersistentDomain(forName: suite)
        }
        let books = (1...50).map { index in
            Gallery(
                gid: "favorite-\(index)", token: "token", title: "Gallery \(index)", rating: 4,
                tags: [], category: .manga, pageCount: 20, postedDate: .distantPast, coverURL: nil, galleryURL: nil
            )
        }
        let page = PageNumber(lastItemTimestamp: "123", nextGalleryID: "50", isNextButtonEnabled: true)
        var initial = FavoritesReducer.State()
        initial.replaceGalleries(index: -1, page: page, galleries: books)
        initial.sortOrder = .favoritedTime
        let reducer = FavoritesReducer()
        let store = Store(initialState: initial) {
            Reduce<FavoritesReducer.State, FavoritesReducer.Action> { state, action in
                // Drive responses manually without network or database side effects.
                _ = reducer._reduce(into: &state, action: action)
                return .none
            }
        }
        let host = UIHostingController(rootView: TabView(selection: .constant(1)) {
            Tab("Home", systemImage: "house", value: 0) { Color.clear }
            Tab("Favorites", systemImage: "heart", value: 1) {
                RefreshFixture(store: store, mode: mode)
            }
            Tab("Search", systemImage: "magnifyingglass", value: 2) { Color.clear }
        }
        .defaultAppStorage(defaults))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(750))
        let list = try XCTUnwrap(findSubview(UICollectionView.self, in: host.view))
        let refresh = try XCTUnwrap(list.refreshControl)
        let path = IndexPath(item: 0, section: 0)
        // A slight pull fully expands the title before recording the resting position.
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top - 8), animated: false)
        try await Task.sleep(for: .milliseconds(350))
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        try await Task.sleep(for: .milliseconds(300))
        let initialY = try XCTUnwrap(list.cellForItem(at: path)).convert(.zero, to: window).y
        for cycle in 1...3 {
            refresh.beginRefreshing()
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top - 60), animated: false)
            refresh.sendActions(for: .valueChanged)
            try await Task.sleep(for: .milliseconds(180))
            XCTAssertEqual(store.loadingState, .loading)
            XCTAssertEqual(list.numberOfItems(inSection: 0), books.count + 1, "Refresh removed the page footer")
            var anchor = path
            var expectedY = initialY
            if cycle == 3 {
                // Scroll away before the response arrives and let the navigation bar collapse.
                list.setContentOffset(CGPoint(x: 0, y: 800), animated: false)
                try await Task.sleep(for: .milliseconds(350))
                let visible = list.indexPathsForVisibleItems.sorted()
                anchor = try XCTUnwrap(visible.dropFirst(visible.count / 2).first)
                expectedY = try XCTUnwrap(list.cellForItem(at: anchor)).convert(.zero, to: window).y
            }
            let results = cycle == 1 ? books : Array(books.reversed())
            store.send(.fetchGalleriesDone(-1, cycle, .success((page, .favoritedTime, results))))
            try await Task.sleep(for: .milliseconds(1200))
            XCTAssertEqual(store.requestRevision, cycle)
            XCTAssertFalse(refresh.isRefreshing)
            let finalY = try XCTUnwrap(list.cellForItem(at: anchor)).convert(.zero, to: window).y
            XCTAssertEqual(finalY, expectedY, accuracy: 1, "\(mode) \(cycle)")
            if cycle < 3 {
                XCTAssertEqual(list.contentOffset.y, -list.adjustedContentInset.top, accuracy: 1)
            }
        }
    }

    private struct RefreshFixture: View {
        @Bindable var store: StoreOf<FavoritesReducer>
        let mode: ListDisplayMode
        @State private var searching = false

        var body: some View {
            var setting = Setting()
            setting.listDisplayMode = mode
            return NavigationStack {
                ZStack {
                    GenericList(
                        galleries: store.galleries ?? [], setting: setting, datasetIdentity: store.index,
                        pageNumber: store.pageNumber, loadingState: store.loadingState ?? .idle,
                        footerLoadingState: store.footerLoadingState ?? .idle,
                        fetchAction: { await store.send(.fetchGalleries()).finish() }
                    )
                }
                .gallerySearch(text: $store.keyword, isPresented: $searching, tagTranslator: .init(), setting: setting)
                .appNavigationTitle(L10n.Localizable.FavoritesView.Title.favorites, isRoot: true)
            }
        }
    }

    @MainActor
    func testSearchActivationDoesNotJumpWaterfallToTop() async throws {
        try await checkSearchTransition(startingAtTop: false)
    }

    @MainActor
    func testSearchTransitionKeepsFirstRowBelowNavigationBar() async throws {
        try await checkSearchTransition(startingAtTop: true)
    }

    @MainActor
    func testDetailListSearchPreservesItemGeometry() async throws {
        try await checkSearchTransition(startingAtTop: true, displayMode: .detail)
    }

    @MainActor
    func testScrolledDetailListSearchPreservesVisibleGallery() async throws {
        try await checkSearchTransition(startingAtTop: false, displayMode: .detail)
    }

    @MainActor
    func testShowAllWaterfallSearchPreservesNavigationGeometry() async throws {
        try await checkSearchTransition(startingAtTop: true, route: .frontpage)
    }

    @MainActor
    func testShowAllDetailSearchPreservesNavigationGeometry() async throws {
        try await checkSearchTransition(startingAtTop: true, displayMode: .detail, route: .frontpage)
    }

    @MainActor
    func testPopularTabSearchPreservesVisibleGallery() async throws {
        try await checkSearchTransition(startingAtTop: false, route: .popular)
    }

    @MainActor
    func testFilteredPopularSearchPreservesVisibleGallery() async throws {
        try await checkSearchTransition(startingAtTop: false, displayMode: .covers, route: .popular, filtered: true)
    }

    private enum SearchTestRoute { case toplists, frontpage, popular }

    @MainActor
    private func checkSearchTransition(
        startingAtTop: Bool, displayMode: ListDisplayMode = .waterfall,
        route: SearchTestRoute = .toplists, filtered: Bool = false
    ) async throws {
        let window = try await activeWindow()
        let previousController = window.rootViewController
        var setting = Setting()
        setting.listDisplayMode = displayMode
        setting.tabBarItems = [.home, .popular, .search]
        let galleries = (0..<80).map { index in
            Gallery(
                gid: "search-test-\(index)", token: "token", title: "Gallery \(index)",
                rating: 4, tags: [], category: .manga, uploader: "Tester", pageCount: 20,
                postedDate: Date(timeIntervalSince1970: 0), coverURL: nil, galleryURL: nil
            )
        }
        var appState = AppReducer.State()
        appState.settingState.setting = setting
        appState.homeState.popularGalleries = Array(galleries.prefix(10))
        appState.homeState.frontpageGalleries = Array(galleries.prefix(20))
        appState.homeState.toplistsGalleries = [11: Array(galleries.prefix(20))]
        appState.homeState.toplistsState.rawGalleries[.yesterday] = galleries
        appState.homeState.frontpageState.galleries = galleries
        appState.homeState.popularState.galleries = galleries
        if filtered { appState.homeState.popularState.filter.minimumRating = 3 }
        let store = StoreOf<AppReducer>(initialState: appState) {
            Scope(state: \AppReducer.State.homeState, action: \Case<AppReducer.Action>.home) {
                Scope(state: \HomeReducer.State.toplistsState, action: \Case<HomeReducer.Action>.toplists) {
                    BindingReducer<ToplistsReducer.State, ToplistsReducer.Action, ToplistsReducer.Action>()
                }
                Scope(state: \HomeReducer.State.frontpageState, action: \Case<HomeReducer.Action>.frontpage) {
                    BindingReducer<FrontpageReducer.State, FrontpageReducer.Action, FrontpageReducer.Action>()
                }
                Scope(state: \HomeReducer.State.popularState, action: \Case<HomeReducer.Action>.popular) {
                    BindingReducer<PopularReducer.State, PopularReducer.Action, PopularReducer.Action>()
                }
            }
            Reduce<AppReducer.State, AppReducer.Action> { state, action in
                if case .home(.setNavigation(let route)) = action {
                    state.homeState.route = route
                }
                if case .tabBar(.setTabBarItemType(let tab)) = action {
                    state.tabBarState.tabBarItemType = tab
                }
                return .none
            }
        }
        let migration = Store(initialState: MigrationReducer.State()) {
            Reduce<MigrationReducer.State, MigrationReducer.Action> { _, _ in .none }
        }
        let host = UIHostingController(rootView: GeometryReader { proxy in
            ZStack {
                TabBarView(store: store)
                MigrationView(store: migration).opacity(0)
            }
            .environment(\.windowSize, proxy.size)
            .navigationViewStyle(.stack)
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.endEditing(true)
            window.rootViewController = previousController
        }
        try await Task.sleep(for: .milliseconds(800))
        switch route {
        case .toplists:
            store.send(.home(.setNavigation(.section(.toplists))), animation: .default)
        case .frontpage:
            store.send(.home(.setNavigation(.section(.frontpage))), animation: .default)
        case .popular:
            store.send(.tabBar(.setTabBarItemType(.popular)))
        }
        try await Task.sleep(for: .milliseconds(800))
        let collection = try XCTUnwrap(findSubview(UICollectionView.self, in: host.view))
        let initialOffset: CGFloat = startingAtTop ? -collection.adjustedContentInset.top : 1600
        collection.setContentOffset(CGPoint(x: 0, y: initialOffset), animated: false)
        try await Task.sleep(for: .milliseconds(400))
        let initialVisibleTop = collection.contentOffset.y + collection.adjustedContentInset.top
        let initialFrame = collection.convert(collection.bounds, to: window)
        let firstIndex = IndexPath(item: 0, section: 0)
        let anchorIndex = try XCTUnwrap(collection.indexPathsForVisibleItems.sorted().first)
        let anchorCell = try XCTUnwrap(collection.cellForItem(at: anchorIndex))
        let initialAnchorY = anchorCell.convert(.zero, to: window).y
        let initialCellWidth = collection.collectionViewLayout.layoutAttributesForItem(at: firstIndex)?.size.width
        let initialCellFrames = Dictionary(
            uniqueKeysWithValues: collection.indexPathsForVisibleItems.compactMap { index in
                collection.collectionViewLayout.layoutAttributesForItem(at: index).map { (index, $0.frame) }
            }
        )
        func snapshot(_ name: String) {
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
            let picture = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
            let attachment = XCTAttachment(image: picture)
            attachment.name = name
            attachment.lifetime = .deleteOnSuccess
            self.add(attachment)
        }
        snapshot("before")
        var visibleTops = [initialVisibleTop]
        let observation = collection.observe(\.contentOffset, options: [.new]) { view, _ in
            visibleTops.append(view.contentOffset.y + view.adjustedContentInset.top)
        }
        defer { observation.invalidate() }
        let search = try XCTUnwrap(findSearchController(in: host))
        XCTAssertTrue(search.hidesNavigationBarDuringPresentation)
        let initialSearch = search.searchBar.convert(search.searchBar.bounds, to: window)
        let navigationBar = try XCTUnwrap(findSubview(UINavigationBar.self, in: host.view))
        let initialNavigationBottom = navigationBar.convert(navigationBar.bounds, to: window).maxY
        var maximumNavigationTransition: CGFloat = 0
        func renderedFrame(of view: UIView) -> CGRect {
            let layer = view.layer.presentation() ?? view.layer
            return layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
        }
        func recordTransition(_ name: String) async throws {
            var metrics = [String]()
            var maximumSearchMovement: CGFloat = 0
            var maximumGalleryMovement: CGFloat = 0
            var maximumNavigationMovement: CGFloat = 0
            var minimumRenderedBottom = initialFrame.maxY
            var lostVisibleGallery = false
            for frame in 0..<40 {
                try await Task.sleep(for: .milliseconds(16))
                let frameInWindow = collection.convert(collection.bounds, to: window)
                let renderedCollectionFrame = renderedFrame(of: collection)
                minimumRenderedBottom = min(minimumRenderedBottom, renderedCollectionFrame.maxY)
                let searchFrame = renderedFrame(of: search.searchBar)
                // The iPad search bar can also change height. Content follows its bottom edge.
                maximumSearchMovement = max(
                    maximumSearchMovement, abs(searchFrame.minY - initialSearch.minY),
                    abs(searchFrame.maxY - initialSearch.maxY)
                )
                let navigationBottom = renderedFrame(of: navigationBar).maxY
                maximumNavigationMovement = max(
                    maximumNavigationMovement, abs(navigationBottom - initialNavigationBottom)
                )
                if let cell = collection.cellForItem(at: anchorIndex) {
                    // End-state offsets miss jumps that only exist in the navigation animation.
                    let renderedY = cell.layer.presentation()?.convert(
                        .zero, to: window.layer.presentation() ?? window.layer
                    ).y ?? cell.convert(.zero, to: window).y
                    maximumGalleryMovement = max(maximumGalleryMovement, abs(renderedY - initialAnchorY))
                } else {
                    lostVisibleGallery = true
                }
                metrics.append(
                    "\(frame): frame=\(frameInWindow) offset=\(collection.contentOffset.y) "
                    + "inset=\(collection.adjustedContentInset) search=\(searchFrame) rendered=\(renderedCollectionFrame)"
                )
                if frame == 0 || frame == 5 { snapshot("\(name)-frame-\(frame)") }
            }
            let attachment = XCTAttachment(string: metrics.joined(separator: "\n"))
            attachment.name = name
            attachment.lifetime = .deleteOnSuccess
            self.add(attachment)
            // Collapsing the native title/search toolbar may move the viewport,
            // but must not jump to another gallery or uncover the host background.
            maximumNavigationTransition = max(
                maximumNavigationTransition, max(maximumSearchMovement, maximumNavigationMovement)
            )
            XCTAssertLessThanOrEqual(
                maximumGalleryMovement, maximumNavigationTransition + 1,
                "Visible gallery jumped beyond the navigation transition during \(name)"
            )
            XCTAssertGreaterThanOrEqual(
                minimumRenderedBottom, initialFrame.maxY - 1,
                "List uncovered the keyboard background during \(name)"
            )
            XCTAssertFalse(lostVisibleGallery, "Visible gallery disappeared during \(name)")
        }
        for cycle in 0..<3 {
            // On a wide iPad the toolbar may show only a magnifier until search is presented.
            if DeviceUtil.isPad && search.searchBar.searchTextField.window == nil {
                search.isActive = true
                for _ in 0..<30 where search.searchBar.searchTextField.window == nil {
                    try await Task.sleep(for: .milliseconds(16))
                }
            }
            XCTAssertTrue(search.searchBar.searchTextField.becomeFirstResponder())
            XCTAssertTrue(search.searchBar.searchTextField.isFirstResponder)
            try await recordTransition("activate-\(cycle)")
            XCTAssertTrue(search.isActive)
            XCTAssertLessThan(window.keyboardLayoutGuide.layoutFrame.minY, window.bounds.maxY - 100)
            if !DeviceUtil.isPad {
                XCTAssertLessThan(search.searchBar.convert(.zero, to: window).y, initialSearch.minY - 1)
            }
            snapshot("focused-\(cycle)")
            XCTAssertTrue(collection === findSubview(UICollectionView.self, in: host.view))
            if DeviceUtil.isPad {
                // The native iPad search presentation doesn't expose a cancel button.
                search.searchBar.searchTextField.resignFirstResponder()
                search.searchBar.delegate?.searchBarCancelButtonClicked?(search.searchBar)
            } else {
                let cancelButton = try XCTUnwrap(findSearchCancelButton(in: search.searchBar))
                cancelButton.sendActions(for: .touchUpInside)
            }
            try await recordTransition("cancel-\(cycle)")
            snapshot("cancelled-\(cycle)")
            XCTAssertFalse(search.isActive)
            XCTAssertFalse(search.searchBar.searchTextField.isFirstResponder)
            XCTAssertTrue(collection === findSubview(UICollectionView.self, in: host.view))
            let finalFrame = collection.convert(collection.bounds, to: window)
            XCTAssertEqual(finalFrame.width, initialFrame.width, accuracy: 0.5)
            XCTAssertEqual(finalFrame.minX, initialFrame.minX, accuracy: 0.5)
            XCTAssertEqual(finalFrame.minY, initialFrame.minY, accuracy: 0.5)
            XCTAssertEqual(
                collection.collectionViewLayout.layoutAttributesForItem(at: firstIndex)?.size.width,
                initialCellWidth
            )
            for (index, initial) in initialCellFrames {
                let final = try XCTUnwrap(collection.collectionViewLayout.layoutAttributesForItem(at: index)?.frame)
                XCTAssertEqual(final.minY, initial.minY, accuracy: 0.5, "Item \(index) moved within the list")
                XCTAssertEqual(final.height, initial.height, accuracy: 0.5, "Item \(index) changed height")
            }
        }
        if startingAtTop {
            XCTAssertLessThanOrEqual(visibleTops.map(abs).max() ?? 0, 1, "Visible tops: \(visibleTops)")
        } else {
            XCTAssertGreaterThan(visibleTops.min() ?? 0, initialVisibleTop - 100, "Visible tops: \(visibleTops)")
            XCTAssertEqual(
                collection.contentOffset.y + collection.adjustedContentInset.top,
                initialVisibleTop, accuracy: 1
            )
        }
    }

    @MainActor
    private func findSearchCancelButton(in view: UIView) -> UIButton? {
        // Exclude the text field's clear button; exercise the system search cancellation action.
        guard !(view is UITextField), !view.isHidden, view.alpha > 0.01 else { return nil }
        if let button = view as? UIButton, button.isEnabled,
           button.allControlEvents.contains(.touchUpInside) {
            return button
        }
        return view.subviews.lazy.compactMap { self.findSearchCancelButton(in: $0) }.first
    }

    @MainActor
    private func findSearchController(in controller: UIViewController) -> UISearchController? {
        if let search = controller.navigationItem.searchController { return search }
        for child in controller.children.reversed() {
            if let search = findSearchController(in: child) { return search }
        }
        return nil
    }

    @MainActor
    private func findSubview<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = findSubview(type, in: child) { return match }
        }
        return nil
    }

    func testPinchDensityUsesViewportWidthAndClampsToReadableColumns() {
        let phone = WaterfallDensity(width: 390)
        XCTAssertEqual(phone.count(offset: 0), 2)
        XCTAssertEqual(phone.count(offset: 100), 3)
        XCTAssertEqual(phone.count(offset: -100), 1)
        XCTAssertEqual(phone.adjustedOffset(from: 0, scale: 0.95), 0)
        XCTAssertEqual(phone.adjustedOffset(from: 0, scale: 1.25), -1)
        XCTAssertEqual(phone.adjustedOffset(from: 0, scale: 0.8), 1)
        XCTAssertEqual(phone.adjustedOffset(from: 1, scale: 0.6), 1)
        XCTAssertEqual(WaterfallDensity(width: 600).count(offset: 0), 3)
        XCTAssertEqual(WaterfallDensity(width: 744).count(offset: 0), 4)
        XCTAssertEqual(WaterfallDensity(width: 1133).count(offset: 1), 6)
        XCTAssertEqual(WaterfallDensity(width: 320).count(offset: 1), 2)
    }

    @MainActor
    func testPinchReflowKeepsAnchorAndClampsToContent() throws {
        let ids = (0..<120).map { WaterfallItemID.gallery(String($0)) }
        let harness = WaterfallLayoutHarness(identifiers: ids + [.footer], measuredHeights: [:])
        let collection = harness.collectionView
        let layout = harness.layout
        collection.contentInset = .init(top: 100, left: 0, bottom: 60, right: 0)
        collection.contentOffset.y = 4200
        collection.layoutIfNeeded()
        let point = CGPoint(x: collection.bounds.midX, y: collection.bounds.midY)
        let anchor = try XCTUnwrap(layout.pinchAnchor(at: point))
        let path = try XCTUnwrap(layout.indexPath(for: anchor.item))
        let initialWidth = layout.currentItemWidth
        for offset in [1, 0, -1] {
            layout.reflow(columnOffset: offset, anchor: anchor)
            let frame = try XCTUnwrap(layout.layoutAttributesForItem(at: path)?.frame)
            XCTAssertEqual(frame.minY + frame.height * anchor.fraction - collection.contentOffset.y,
                           anchor.viewportY, accuracy: 1)
            XCTAssertTrue(collection.indexPathsForVisibleItems.contains(path))
            XCTAssertEqual(frame.width == initialWidth, offset == 0)
        }
        layout.reflow(columnOffset: 1, anchor: .init(item: ids[119], fraction: 1, viewportY: 10))
        XCTAssertEqual(collection.bounds.maxY, collection.contentSize.height + 60, accuracy: 1)
        layout.reflow(columnOffset: 0, anchor: .init(item: ids[0], fraction: 0, viewportY: 400))
        XCTAssertEqual(collection.contentOffset.y, -100, accuracy: 1)
    }

    func testThumbnailInformationHeightIsStableAndContentDependent() {
        var shortTitleGallery = Gallery.preview
        shortTitleGallery.title = "Short"
        var longTitleGallery = Gallery.preview
        longTitleGallery.title = String(repeating: "Long title ", count: 12)
        var setting = Setting()
        setting.showsTagsInList = false

        let shortHeight = GalleryThumbnailCell.informationHeight(
            gallery: shortTitleGallery,
            setting: setting,
            availableWidth: 180
        )
        let longHeight = GalleryThumbnailCell.informationHeight(
            gallery: longTitleGallery,
            setting: setting,
            availableWidth: 180
        )

        XCTAssertEqual(
            shortHeight,
            GalleryThumbnailCell.informationHeight(
                gallery: shortTitleGallery,
                setting: setting,
                availableWidth: 180
            )
        )
        XCTAssertGreaterThan(longHeight, shortHeight)
    }

    func testCacheStatusUsesAStableWaterfallHeight() {
        var setting = Setting()
        setting.showsTagsInList = false
        let presentation = GalleryListPresentation(
            coverURL: nil,
            status: GalleryListStatus(
                text: "Downloading",
                detailText: "12 / 30",
                message: nil,
                systemImage: "arrow.down.circle.fill",
                tone: .accent,
                progress: 0.4
            )
        )
        let normalHeight = GalleryThumbnailCell.informationHeight(
            gallery: .preview,
            setting: setting,
            availableWidth: 180
        )
        let cacheHeight = GalleryThumbnailCell.informationHeight(
            gallery: .preview,
            setting: setting,
            availableWidth: 180,
            presentation: presentation
        )

        XCTAssertEqual(
            cacheHeight - normalHeight,
            GalleryThumbnailCell.statusInformationHeight
        )
    }

    func testPlacesItemsInShortestColumnAndBreaksTiesToLeadingColumn() {
        let result = WaterfallLayoutCalculator.calculate(
            containerWidth: 220,
            columnCount: 2,
            spacing: 10,
            sectionInsets: .init(top: 10, left: 10, bottom: 10, right: 10),
            items: [
                .init(height: 100, spansAllColumns: false),
                .init(height: 60, spansAllColumns: false),
                .init(height: 50, spansAllColumns: false),
                .init(height: 30, spansAllColumns: false)
            ]
        )

        XCTAssertEqual(result.frames[0], .init(x: 10, y: 10, width: 95, height: 100))
        XCTAssertEqual(result.frames[1], .init(x: 115, y: 10, width: 95, height: 60))
        XCTAssertEqual(result.frames[2], .init(x: 115, y: 80, width: 95, height: 50))
        XCTAssertEqual(result.frames[3], .init(x: 10, y: 120, width: 95, height: 30))
        XCTAssertEqual(result.contentHeight, 160)
    }

    func testFullWidthItemStartsBelowEveryColumn() {
        let result = WaterfallLayoutCalculator.calculate(
            containerWidth: 220,
            columnCount: 2,
            spacing: 10,
            sectionInsets: .init(top: 10, left: 10, bottom: 10, right: 10),
            items: [
                .init(height: 100, spansAllColumns: false),
                .init(height: 60, spansAllColumns: false),
                .init(height: 50, spansAllColumns: true)
            ]
        )

        XCTAssertEqual(result.frames[2], .init(x: 10, y: 120, width: 200, height: 50))
        XCTAssertEqual(result.contentHeight, 180)
    }

    func testLargeLayoutStaysInsideBoundsWithoutOverlaps() {
        let insets = UIEdgeInsets(top: 8, left: 16, bottom: 16, right: 16)
        let items = (0..<10_000).map { index in
            WaterfallLayoutItem(
                height: CGFloat(80 + (index * 47) % 240),
                spansAllColumns: false
            )
        }
        let result = WaterfallLayoutCalculator.calculate(
            containerWidth: 1024,
            columnCount: 5,
            spacing: 12,
            sectionInsets: insets,
            items: items
        )

        XCTAssertEqual(result.frames.count, items.count)
        for frame in result.frames {
            XCTAssertGreaterThanOrEqual(frame.minX, insets.left)
            XCTAssertLessThanOrEqual(frame.maxX, 1024 - insets.right + 0.001)
        }

        var activeFrames = [CGRect]()
        for frame in result.frames.sorted(by: { $0.minY < $1.minY }) {
            activeFrames.removeAll { $0.maxY <= frame.minY }
            XCTAssertFalse(activeFrames.contains(where: { $0.intersects(frame) }))
            activeFrames.append(frame)
        }
    }

    func testEmptyLayoutHasNoContentHeight() {
        let result = WaterfallLayoutCalculator.calculate(
            containerWidth: 390,
            columnCount: 2,
            spacing: 12,
            sectionInsets: .init(top: 8, left: 12, bottom: 16, right: 12),
            items: []
        )

        XCTAssertTrue(result.frames.isEmpty)
        XCTAssertEqual(result.contentHeight, 0)
    }

    func testInvalidGeometryReturnsEmptyLayout() {
        let item = WaterfallLayoutItem(height: 100, spansAllColumns: false)

        let zeroWidth = WaterfallLayoutCalculator.calculate(
            containerWidth: 0,
            columnCount: 2,
            spacing: 12,
            sectionInsets: .zero,
            items: [item]
        )
        let zeroColumns = WaterfallLayoutCalculator.calculate(
            containerWidth: 390,
            columnCount: 0,
            spacing: 12,
            sectionInsets: .zero,
            items: [item]
        )

        XCTAssertTrue(zeroWidth.frames.isEmpty)
        XCTAssertEqual(zeroWidth.contentHeight, 0)
        XCTAssertTrue(zeroColumns.frames.isEmpty)
        XCTAssertEqual(zeroColumns.contentHeight, 0)
    }

    @MainActor
    func testIncrementalMeasuredHeightRelayoutMatchesFullCalculation() {
        let identifiers = galleryIdentifiers(count: 18) + [.footer]
        var heights = measuredHeights(for: identifiers)
        let harness = WaterfallLayoutHarness(
            identifiers: identifiers,
            measuredHeights: heights
        )
        let stableColumns = columnAssignments(
            identifiers: identifiers,
            layout: harness.layout
        )

        assertLayout(
            harness.layout,
            matches: expectedLayout(
                identifiers: identifiers,
                heights: heights,
                columnAssignments: stableColumns
            )
        )

        heights[.gallery("gallery-1")] = 242
        heights[.gallery("gallery-7")] = 48
        harness.updateMeasuredHeights([
            .gallery("gallery-1"): 242,
            .gallery("gallery-7"): 48
        ])

        assertLayout(
            harness.layout,
            matches: expectedLayout(
                identifiers: identifiers,
                heights: heights,
                columnAssignments: stableColumns
            )
        )
    }

    @MainActor
    func testMeasuredHeightUpdatesKeepGalleryColumnsStable() {
        let identifiers = galleryIdentifiers(count: 12) + [.footer]
        let harness = WaterfallLayoutHarness(
            identifiers: identifiers,
            measuredHeights: [:]
        )
        let originalColumns = Dictionary(
            uniqueKeysWithValues: identifiers.compactMap { identifier in
                harness.layout.indexPath(for: identifier).flatMap {
                    harness.layout.layoutAttributesForItem(at: $0).map {
                        (identifier, $0.frame.minX)
                    }
                }
            }
        )

        var updatedHeights = Dictionary(
            uniqueKeysWithValues: identifiers.enumerated().map { index, identifier in
                (identifier, identifier == .footer ? 50 : CGFloat(40 + index * 17))
            }
        )
        updatedHeights[.gallery("gallery-0")] = 1_200
        harness.updateMeasuredHeights(updatedHeights)

        for identifier in identifiers {
            guard let indexPath = harness.layout.indexPath(for: identifier),
                  let attributes = harness.layout.layoutAttributesForItem(at: indexPath),
                  let originalX = originalColumns[identifier]
            else {
                XCTFail("Missing layout attributes for \(identifier)")
                continue
            }
            XCTAssertEqual(attributes.frame.minX, originalX, accuracy: 0.001)
        }
    }

    @MainActor
    func testSpatialQueryMatchesBruteForceAfterHeightChangesAndAppend() {
        var identifiers = galleryIdentifiers(count: 18) + [.footer]
        var heights = measuredHeights(for: identifiers)
        let harness = WaterfallLayoutHarness(
            identifiers: identifiers,
            measuredHeights: heights
        )
        var stableColumns = columnAssignments(
            identifiers: identifiers,
            layout: harness.layout
        )

        heights[.gallery("gallery-2")] = 260
        heights[.gallery("gallery-9")] = 54
        harness.updateMeasuredHeights([
            .gallery("gallery-2"): 260,
            .gallery("gallery-9"): 54
        ])
        var expected = expectedLayout(
            identifiers: identifiers,
            heights: heights,
            columnAssignments: stableColumns
        )
        assertSpatialQueries(harness.layout, expected: expected)

        identifiers.removeLast()
        let appendedIdentifiers = galleryIdentifiers(in: 18..<24)
        identifiers.append(contentsOf: appendedIdentifiers)
        identifiers.append(.footer)
        heights.merge(measuredHeights(for: appendedIdentifiers)) { _, new in new }
        harness.replaceItems(
            identifiers,
            measuredHeights: Dictionary(
                uniqueKeysWithValues: appendedIdentifiers.map { ($0, heights[$0]!) }
            )
        )
        stableColumns = columnAssignments(
            identifiers: identifiers,
            layout: harness.layout
        )

        expected = expectedLayout(
            identifiers: identifiers,
            heights: heights,
            columnAssignments: stableColumns
        )
        assertLayout(harness.layout, matches: expected)
        assertSpatialQueries(harness.layout, expected: expected)
    }

    @MainActor
    func testDiffableAppendSnapshotAfterLayoutItemsMatchesFullCalculation() {
        var identifiers = galleryIdentifiers(count: 18) + [.footer]
        var heights = measuredHeights(for: identifiers)
        let harness = WaterfallDiffableLayoutHarness(
            identifiers: identifiers,
            measuredHeights: heights
        )

        let appendedIdentifiers = galleryIdentifiers(in: 18..<30)
        identifiers.removeLast()
        identifiers.append(contentsOf: appendedIdentifiers)
        identifiers.append(.footer)
        let appendedHeights = measuredHeights(for: appendedIdentifiers)
        heights.merge(appendedHeights) { _, new in new }

        harness.applyAppendSnapshot(
            identifiers,
            measuredHeights: appendedHeights
        )

        let expected = expectedLayout(
            identifiers: identifiers,
            heights: heights,
            columnAssignments: columnAssignments(
                identifiers: identifiers,
                layout: harness.layout
            )
        )
        assertLayout(harness.layout, matches: expected)
        assertSpatialQueries(harness.layout, expected: expected)
        XCTAssertEqual(harness.itemIdentifiers, identifiers)
    }

    @MainActor
    func testDiffableReplacementSnapshotAfterLayoutItemsMatchesFullCalculation() {
        let initialIdentifiers = galleryIdentifiers(count: 18) + [.footer]
        let replacementIdentifiers =
            (30..<47).map { WaterfallItemID.gallery("replacement-\($0)") }
            + [.footer]
        let replacementHeights = measuredHeights(for: replacementIdentifiers)
        let harness = WaterfallDiffableLayoutHarness(
            identifiers: initialIdentifiers,
            measuredHeights: measuredHeights(for: initialIdentifiers)
        )

        harness.applyReplacementSnapshot(
            replacementIdentifiers,
            measuredHeights: replacementHeights
        )

        let expected = expectedLayout(
            identifiers: replacementIdentifiers,
            heights: replacementHeights,
            columnAssignments: columnAssignments(
                identifiers: replacementIdentifiers,
                layout: harness.layout
            )
        )
        assertLayout(harness.layout, matches: expected)
        assertSpatialQueries(harness.layout, expected: expected)
        XCTAssertEqual(harness.itemIdentifiers, replacementIdentifiers)
    }

    func testDatasetClassifierRecognizesAppendWithinSameDataset() {
        let oldIdentifiers = galleryIdentifiers(count: 3) + [.footer]
        let newIdentifiers = galleryIdentifiers(count: 6) + [.footer]

        XCTAssertEqual(
            WaterfallDatasetUpdateKind.classify(
                oldIdentifiers: oldIdentifiers,
                newIdentifiers: newIdentifiers,
                hasExistingSnapshot: true,
                datasetChanged: false
            ),
            .append
        )
    }

    func testDatasetClassifierRejectsSharedPrefixAcrossDatasets() {
        let oldIdentifiers = galleryIdentifiers(count: 3) + [.footer]
        let newIdentifiers = galleryIdentifiers(count: 6) + [.footer]

        XCTAssertEqual(
            WaterfallDatasetUpdateKind.classify(
                oldIdentifiers: oldIdentifiers,
                newIdentifiers: newIdentifiers,
                hasExistingSnapshot: true,
                datasetChanged: true
            ),
            .replace
        )
    }

    func testDatasetClassifierReplacesIdenticalItemsAfterFullReload() {
        let identifiers = galleryIdentifiers(count: 3) + [.footer]

        XCTAssertEqual(
            WaterfallDatasetUpdateKind.classify(
                oldIdentifiers: identifiers,
                newIdentifiers: identifiers,
                hasExistingSnapshot: true,
                datasetChanged: true
            ),
            .replace
        )
    }

    func testContentCommitGateDefersChangesUntilScrollingAndPendingCommitsFinish() {
        let cases: [(
            contentChanged: Bool,
            isActivelyScrolling: Bool,
            hasPendingCommit: Bool,
            expected: Bool
        )] = [
            (false, false, false, false),
            (false, false, true, true),
            (false, true, false, false),
            (false, true, true, true),
            (true, false, false, false),
            (true, false, true, true),
            (true, true, false, true),
            (true, true, true, true)
        ]

        for testCase in cases {
            XCTAssertEqual(
                WaterfallContentCommitGate.shouldDefer(
                    contentChanged: testCase.contentChanged,
                    isActivelyScrolling: testCase.isActivelyScrolling,
                    hasPendingCommit: testCase.hasPendingCommit
                ),
                testCase.expected
            )
        }

        XCTAssertTrue(
            WaterfallContentCommitGate.shouldDefer(
                contentChanged: false,
                loadingStateChanged: true,
                isActivelyScrolling: true,
                hasPendingCommit: false
            )
        )
    }

    func testRefreshStateMachineWaitsForCommittedContentAfterOperationCompletes() {
        var stateMachine = GalleryRefreshStateMachine()

        XCTAssertTrue(stateMachine.begin())
        XCTAssertEqual(stateMachine.phase, .refreshing)
        XCTAssertFalse(stateMachine.contentDidCommit(isLoading: true, isScrolling: false))
        XCTAssertFalse(stateMachine.operationCompleted(isScrolling: false))
        XCTAssertEqual(stateMachine.phase, .waitingForContent)
        XCTAssertTrue(stateMachine.contentDidCommit(isLoading: false, isScrolling: false))
        XCTAssertEqual(stateMachine.phase, .idle)
    }

    func testRefreshStateMachineWaitsForFastOperationGestureToEnd() {
        var stateMachine = GalleryRefreshStateMachine()

        XCTAssertTrue(stateMachine.begin())
        XCTAssertFalse(stateMachine.operationCompleted(isScrolling: true))
        XCTAssertEqual(stateMachine.phase, .waitingForContent)
        XCTAssertFalse(stateMachine.contentDidCommit(isLoading: false, isScrolling: true))
        XCTAssertEqual(stateMachine.phase, .waitingForScrollEnd)
        XCTAssertTrue(stateMachine.scrollingDidEnd())
        XCTAssertEqual(stateMachine.phase, .idle)
    }

    func testRefreshStateMachineAcceptsContentBeforeOperationCompletes() {
        var stateMachine = GalleryRefreshStateMachine()

        XCTAssertTrue(stateMachine.begin())
        XCTAssertFalse(stateMachine.contentDidCommit(isLoading: true, isScrolling: false))
        XCTAssertFalse(stateMachine.contentDidCommit(isLoading: false, isScrolling: false))
        XCTAssertTrue(stateMachine.operationCompleted(isScrolling: false))
        XCTAssertEqual(stateMachine.phase, .idle)
    }

    func testRefreshStateMachineAcceptsCoalescedTerminalContentUpdate() {
        var stateMachine = GalleryRefreshStateMachine()

        XCTAssertTrue(stateMachine.begin())
        XCTAssertFalse(stateMachine.contentDidCommit(isLoading: false, isScrolling: false))
        XCTAssertTrue(stateMachine.operationCompleted(isScrolling: false))
        XCTAssertEqual(stateMachine.phase, .idle)
    }

    func testRefreshStateMachineAcceptsCoalescedTerminalContentAfterOperationCompletes() {
        var stateMachine = GalleryRefreshStateMachine()

        XCTAssertTrue(stateMachine.begin())
        XCTAssertFalse(stateMachine.operationCompleted(isScrolling: false))
        XCTAssertEqual(stateMachine.phase, .waitingForContent)
        XCTAssertTrue(stateMachine.contentDidCommit(isLoading: false, isScrolling: false))
        XCTAssertEqual(stateMachine.phase, .idle)
    }

    func testRefreshWaitsWhenScrollEndsBeforeDeferredTerminalRevisionCommits() {
        var stateMachine = GalleryRefreshStateMachine()

        XCTAssertTrue(stateMachine.begin())
        XCTAssertFalse(stateMachine.contentDidCommit(isLoading: true, isScrolling: true))
        XCTAssertFalse(stateMachine.operationCompleted(isScrolling: true))
        XCTAssertEqual(stateMachine.phase, .waitingForContent)
        XCTAssertFalse(stateMachine.scrollingDidEnd())
        XCTAssertEqual(stateMachine.phase, .waitingForContent)
        XCTAssertTrue(stateMachine.contentDidCommit(isLoading: false, isScrolling: false))
        XCTAssertEqual(stateMachine.phase, .idle)
    }

    func testRefreshStateMachineRejectsDuplicateRefreshesAndCompletions() {
        var stateMachine = GalleryRefreshStateMachine()

        XCTAssertTrue(stateMachine.begin())
        XCTAssertFalse(stateMachine.begin())
        XCTAssertFalse(stateMachine.operationCompleted(isScrolling: false))
        XCTAssertFalse(stateMachine.operationCompleted(isScrolling: false))
        XCTAssertTrue(stateMachine.contentDidCommit(isLoading: false, isScrolling: false))
        XCTAssertFalse(stateMachine.contentDidCommit(isLoading: false, isScrolling: false))
        XCTAssertFalse(stateMachine.scrollingDidEnd())
    }

    private func galleryIdentifiers(count: Int) -> [WaterfallItemID] {
        galleryIdentifiers(in: 0..<count)
    }

    private func galleryIdentifiers(in range: Range<Int>) -> [WaterfallItemID] {
        range.map { .gallery("gallery-\($0)") }
    }

    private func measuredHeights(
        for identifiers: [WaterfallItemID]
    ) -> [WaterfallItemID: CGFloat] {
        Dictionary(uniqueKeysWithValues: identifiers.enumerated().map { index, identifier in
            let height: CGFloat = identifier == .footer
                ? 50
                : CGFloat(90 + (index * 43) % 170)
            return (identifier, height)
        })
    }

    private func expectedLayout(
        identifiers: [WaterfallItemID],
        heights: [WaterfallItemID: CGFloat],
        columnAssignments: [Int?]? = nil
    ) -> WaterfallLayoutResult {
        WaterfallLayoutCalculator.calculate(
            containerWidth: waterfallTestWidth,
            columnCount: 2,
            spacing: 12,
            sectionInsets: .init(top: 8, left: 12, bottom: 16, right: 12),
            items: identifiers.map {
                WaterfallLayoutItem(
                    height: heights[$0]!,
                    spansAllColumns: $0 == .footer
                )
            },
            columnAssignments: columnAssignments
        )
    }

    private func columnAssignments(
        identifiers: [WaterfallItemID],
        layout: WaterfallCollectionLayout
    ) -> [Int?] {
        identifiers.map { identifier in
            guard identifier != .footer,
                  let indexPath = layout.indexPath(for: identifier),
                  let attributes = layout.layoutAttributesForItem(at: indexPath)
            else { return nil }
            return attributes.frame.midX < waterfallTestWidth / 2 ? 0 : 1
        }
    }

    private func assertLayout(
        _ layout: WaterfallCollectionLayout,
        matches expected: WaterfallLayoutResult,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let attributes = (0..<expected.frames.count).compactMap {
            layout.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
        }
        XCTAssertEqual(attributes.count, expected.frames.count, file: file, line: line)
        for (attribute, expectedFrame) in zip(attributes, expected.frames) {
            assertEqual(attribute.frame, expectedFrame, file: file, line: line)
        }
        XCTAssertEqual(
            layout.collectionViewContentSize.height,
            expected.contentHeight,
            accuracy: 0.001,
            file: file,
            line: line
        )
    }

    private func assertSpatialQueries(
        _ layout: WaterfallCollectionLayout,
        expected: WaterfallLayoutResult,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var rects = stride(
            from: CGFloat(-256),
            through: expected.contentHeight + 256,
            by: CGFloat(137)
        ).map {
            CGRect(x: 0, y: $0, width: waterfallTestWidth, height: 233)
        }
        rects.append(contentsOf: [
            .init(x: 0, y: 511.75, width: waterfallTestWidth, height: 1),
            .init(x: 0, y: 500, width: waterfallTestWidth, height: 600),
            .init(
                x: 0,
                y: expected.contentHeight / 2,
                width: waterfallTestWidth / 2,
                height: 1_100
            ),
            .init(
                x: waterfallTestWidth / 2,
                y: expected.contentHeight / 3,
                width: waterfallTestWidth / 2,
                height: 900
            ),
            .init(
                x: 0,
                y: -500,
                width: waterfallTestWidth,
                height: expected.contentHeight + 1_000
            ),
            .init(x: 0, y: 0, width: waterfallTestWidth, height: 0)
        ])

        for rect in rects {
            let expectedIndexPaths = Set(expected.frames.enumerated().compactMap { index, frame in
                frame.intersects(rect) ? IndexPath(item: index, section: 0) : nil
            })
            let actualIndexPaths = Set(
                (layout.layoutAttributesForElements(in: rect) ?? []).map(\.indexPath)
            )
            XCTAssertEqual(
                actualIndexPaths,
                expectedIndexPaths,
                "Query rect: \(rect)",
                file: file,
                line: line
            )
        }
    }

    private func assertEqual(
        _ actual: CGRect,
        _ expected: CGRect,
        file: StaticString,
        line: UInt
    ) {
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.001, file: file, line: line)
    }
}

@MainActor
private final class WaterfallLayoutHarness {
    let layout = WaterfallCollectionLayout()
    let collectionView: UICollectionView
    private let dataSource: WaterfallLayoutDataSource

    init(
        identifiers: [WaterfallItemID],
        measuredHeights: [WaterfallItemID: CGFloat]
    ) {
        dataSource = .init(itemCount: identifiers.count)
        collectionView = UICollectionView(
            frame: .init(x: 0, y: 0, width: waterfallTestWidth, height: 844),
            collectionViewLayout: layout
        )
        collectionView.register(
            WaterfallLayoutTestCell.self,
            forCellWithReuseIdentifier: WaterfallLayoutDataSource.reuseIdentifier
        )
        collectionView.dataSource = dataSource

        layout.setItems(
            identifiers,
            estimatedGalleryExtraHeight: 125,
            estimatedFooterHeight: 50
        )
        reloadLayout()
        _ = layout.updateMeasuredHeights(measuredHeights)
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
    }

    func updateMeasuredHeights(_ heights: [WaterfallItemID: CGFloat]) {
        XCTAssertTrue(layout.updateMeasuredHeights(heights))
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
    }

    func replaceItems(
        _ identifiers: [WaterfallItemID],
        measuredHeights: [WaterfallItemID: CGFloat]
    ) {
        dataSource.itemCount = identifiers.count
        layout.setItems(
            identifiers,
            estimatedGalleryExtraHeight: 125,
            estimatedFooterHeight: 50
        )
        _ = layout.updateMeasuredHeights(measuredHeights)
        reloadLayout()
    }

    private func reloadLayout() {
        collectionView.reloadData()
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
    }
}

@MainActor
private final class WaterfallLayoutDataSource: NSObject, UICollectionViewDataSource {
    static let reuseIdentifier = "WaterfallLayoutTestCell"

    var itemCount: Int

    init(itemCount: Int) {
        self.itemCount = itemCount
    }

    func collectionView(
        _ collectionView: UICollectionView,
        numberOfItemsInSection section: Int
    ) -> Int {
        itemCount
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        collectionView.dequeueReusableCell(
            withReuseIdentifier: Self.reuseIdentifier,
            for: indexPath
        )
    }
}

@MainActor
private final class WaterfallDiffableLayoutHarness {
    let layout = WaterfallCollectionLayout()
    let collectionView: UICollectionView
    private var dataSource:
        UICollectionViewDiffableDataSource<Int, WaterfallItemID>!

    var itemIdentifiers: [WaterfallItemID] {
        dataSource.snapshot().itemIdentifiers
    }

    init(
        identifiers: [WaterfallItemID],
        measuredHeights: [WaterfallItemID: CGFloat]
    ) {
        collectionView = UICollectionView(
            frame: .init(
                x: 0,
                y: 0,
                width: waterfallTestWidth,
                height: 844
            ),
            collectionViewLayout: layout
        )
        collectionView.register(
            WaterfallLayoutTestCell.self,
            forCellWithReuseIdentifier: WaterfallLayoutDataSource.reuseIdentifier
        )
        dataSource = UICollectionViewDiffableDataSource<Int, WaterfallItemID>(
            collectionView: collectionView
        ) { collectionView, indexPath, _ in
            collectionView.dequeueReusableCell(
                withReuseIdentifier: WaterfallLayoutDataSource.reuseIdentifier,
                for: indexPath
            )
        }

        layout.setItems(
            identifiers,
            estimatedGalleryExtraHeight: 125,
            estimatedFooterHeight: 50
        )
        var snapshot = NSDiffableDataSourceSnapshot<Int, WaterfallItemID>()
        snapshot.appendSections([0])
        snapshot.appendItems(identifiers)
        dataSource.applySnapshotUsingReloadData(snapshot)
        prepare()
        _ = layout.updateMeasuredHeights(measuredHeights)
        prepare()
    }

    func applyAppendSnapshot(
        _ identifiers: [WaterfallItemID],
        measuredHeights: [WaterfallItemID: CGFloat]
    ) {
        layout.setItems(
            identifiers,
            estimatedGalleryExtraHeight: 125,
            estimatedFooterHeight: 50
        )
        _ = layout.updateMeasuredHeights(measuredHeights)

        var snapshot = NSDiffableDataSourceSnapshot<Int, WaterfallItemID>()
        snapshot.appendSections([0])
        snapshot.appendItems(identifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        prepare()
    }

    func applyReplacementSnapshot(
        _ identifiers: [WaterfallItemID],
        measuredHeights: [WaterfallItemID: CGFloat]
    ) {
        layout.resetColumnAssignments()
        layout.setItems(
            identifiers,
            estimatedGalleryExtraHeight: 125,
            estimatedFooterHeight: 50
        )
        _ = layout.updateMeasuredHeights(measuredHeights)

        var snapshot = NSDiffableDataSourceSnapshot<Int, WaterfallItemID>()
        snapshot.appendSections([0])
        snapshot.appendItems(identifiers)
        dataSource.applySnapshotUsingReloadData(snapshot)
        prepare()
    }

    private func prepare() {
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
    }
}

private final class WaterfallLayoutTestCell: UICollectionViewCell {
    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        layoutAttributes
    }
}

final class JHenTaiCacheImporterTests: XCTestCase {
    private var directoryURL: URL!

    override func setUpWithError() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("123456 - Imported Gallery", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        if let directoryURL {
            try? FileManager.default.removeItem(
                at: directoryURL.deletingLastPathComponent()
            )
        }
    }

    func testImportsJHenTaiMetadataAndZeroBasedPageFiles() throws {
        try writeMetadata(pageCount: 3, downloadsOriginalImages: true)
        try Data([0x01]).write(to: directoryURL.appendingPathComponent("0.jpg"))
        try Data([0x02, 0x03]).write(to: directoryURL.appendingPathComponent("2.png"))

        let item = try XCTUnwrap(
            JHenTaiCacheImporter.importItem(
                from: directoryURL,
                maximumMetadataByteCount: 1_000_000
            )
        )

        XCTAssertEqual(item.id, "123456")
        XCTAssertEqual(item.displayTitle, "Imported Gallery")
        XCTAssertEqual(item.gallery.category, .manga)
        XCTAssertEqual(item.pageCount, 3)
        XCTAssertEqual(item.pageFiles, [1: "0.jpg", 3: "2.png"])
        XCTAssertEqual(item.coverFileName, "0.jpg")
        XCTAssertEqual(item.remoteImageURLs[2]?.absoluteString, "https://example.com/1.jpg")
        XCTAssertEqual(
            item.originalImageURLs[2]?.absoluteString,
            "https://example.com/original-1.jpg"
        )
        XCTAssertEqual(item.imageQuality, .original)
        XCTAssertEqual(item.status, .paused)
        XCTAssertEqual(item.byteCount, 3)
    }

    func testMarksFullyImportedJHenTaiGalleryCompleted() throws {
        try writeMetadata(pageCount: 2, downloadsOriginalImages: false)
        try Data([0x01]).write(to: directoryURL.appendingPathComponent("0.webp"))
        try Data([0x02]).write(to: directoryURL.appendingPathComponent("1.jpeg"))

        let item = try XCTUnwrap(
            JHenTaiCacheImporter.importItem(
                from: directoryURL,
                maximumMetadataByteCount: 1_000_000
            )
        )

        XCTAssertEqual(item.cachedPageCount, 2)
        XCTAssertEqual(item.status, .completed)
        XCTAssertTrue(item.isComplete)
        XCTAssertEqual(item.imageQuality, .standard)
    }

    func testFillingImportedHoleDoesNotOverwriteFollowingPage() throws {
        try writeMetadata(pageCount: 3, downloadsOriginalImages: false)
        let next = directoryURL.appendingPathComponent("002.jpg")
        try Data([1]).write(to: directoryURL.appendingPathComponent("000.jpg"))
        try Data([3]).write(to: next)
        let item = try XCTUnwrap(JHenTaiCacheImporter.importItem(
            from: directoryURL, maximumMetadataByteCount: 1_000_000
        ))
        let destination = try GalleryPageFile.destination(in: directoryURL, item: item, index: 2, extension: "jpg")
        XCTAssertEqual(destination.lastPathComponent, "001.jpg")
        try Data([2]).write(to: destination, options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: next), Data([3]))
        XCTAssertEqual(JHenTaiCacheImporter.importedPageFiles(in: directoryURL, pageCount: 3),
                       [1: "000.jpg", 2: "001.jpg", 3: "002.jpg"])
        let alternate = try GalleryPageFile.destination(in: directoryURL, item: item, index: 2, extension: "jpg")
        XCTAssertNotEqual(alternate, destination)
        XCTAssertEqual(Int(alternate.deletingPathExtension().lastPathComponent), 1)
        XCTAssertThrowsError(try GalleryPageFile.destination(in: directoryURL, item: item, index: 3, extension: "jpg"))
    }

    func testRejectsDirectoryWithoutJHenTaiMetadata() {
        XCTAssertNil(
            JHenTaiCacheImporter.importItem(
                from: directoryURL,
                maximumMetadataByteCount: 1_000_000
            )
        )
    }

    private func writeMetadata(
        pageCount: Int,
        downloadsOriginalImages: Bool
    ) throws {
        let images = (0..<pageCount).map { index in
            [
                "url": "https://example.com/\(index).jpg",
                "originalImageUrl": "https://example.com/original-\(index).jpg",
                "downloadStatus": 4
            ] as [String: Any]
        }
        let imagesData = try JSONSerialization.data(withJSONObject: images)
        let payload: [String: Any] = [
            "gallery": [
                "gid": 123456,
                "token": "token",
                "title": "Imported Gallery",
                "category": "Manga",
                "pageCount": pageCount,
                "galleryUrl": "https://e-hentai.org/g/123456/token/",
                "uploader": "Uploader",
                "publishTime": "2026-07-18 12:30:00",
                "insertTime": "2026-07-18 12:31:00",
                "downloadOriginalImage": downloadsOriginalImages
            ],
            "images": try XCTUnwrap(String(data: imagesData, encoding: .utf8))
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        try data.write(to: directoryURL.appendingPathComponent("metadata"))
    }
}

final class GalleryIdentityTests: XCTestCase {
    func testEqualGalleryValuesHaveEqualHashes() {
        let first = makeGallery(title: "First")
        let second = makeGallery(title: "Updated")

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.hashValue, second.hashValue)
        XCTAssertEqual(Set([first, second]).count, 1)
    }

    private func makeGallery(title: String) -> Gallery {
        .init(
            gid: "1",
            token: "token",
            title: title,
            rating: 4,
            tags: [],
            category: .doujinshi,
            uploader: nil,
            pageCount: 10,
            postedDate: .distantPast,
            coverURL: nil,
            galleryURL: nil
        )
    }
}

final class WebLoginCompletionPolicyTests: XCTestCase {
    func testExistingCredentialsDoNotCompleteBeforeLoginPageIsPresented() {
        var policy = WebLoginCompletionPolicy()

        XCTAssertFalse(
            policy.shouldComplete(
                navigationURL: URL(string: "https://forums.e-hentai.org/index.php"),
                hasCredentials: true
            )
        )
    }

    func testLoginPageDoesNotCompleteWithExistingCredentials() {
        var policy = WebLoginCompletionPolicy()

        XCTAssertFalse(
            policy.shouldComplete(
                navigationURL: Defaults.URL.webLogin,
                hasCredentials: true
            )
        )
        XCTAssertTrue(policy.hasPresentedLoginPage)
    }

    func testAuthenticatedNavigationCompletesAfterPresentingLoginPage() {
        var policy = WebLoginCompletionPolicy()
        _ = policy.shouldComplete(
            navigationURL: Defaults.URL.webLogin,
            hasCredentials: false
        )

        XCTAssertTrue(
            policy.shouldComplete(
                navigationURL: URL(string: "https://forums.e-hentai.org/index.php"),
                hasCredentials: true
            )
        )
    }
}

final class TagSuggestionEngineTests: XCTestCase {
    func testNamespaceAndQuotedCompletionsKeepBoundaries() throws {
        let artist = TagTranslation(namespace: .artist, key: "first last", value: "Artist")
        let text = #"title -a:"first la"#
        let suggestion = try XCTUnwrap(TagSuggestionEngine.suggestions(
            for: text, translations: ["artistfirst last": artist]
        ).first)
        XCTAssertEqual(TagSuggestionEngine.completing(text, with: suggestion), #"title -a:"first last$" "#)
        XCTAssertEqual(TagSuggestionEngine.textForContinuedEditing("-l:japanese"), "-l:japanese ")
        XCTAssertEqual(TagSuggestionEngine.completing("extrafirst la", with: suggestion), "extrafirst la")
        let short = try XCTUnwrap(TagSuggestionEngine.suggestions(
            for: "first", translations: ["artistfirst last": artist]
        ).first)
        XCTAssertEqual(TagSuggestionEngine.completing("myfirst", with: short), "myfirst")
        let alternate = #"a:"first last"$l:chinese$"#
        let normalized = TagSuggestionEngine.normalizedText(alternate)
        XCTAssertEqual(normalized, #"a:"first last"$ l:chinese$"#)
        let term = try XCTUnwrap(GalleryLocalSearchMatcher(normalized).terms.first)
        XCTAssertEqual(term.text, "first last")
        XCTAssertTrue(term.exact)
        XCTAssertEqual(GalleryLocalSearchMatcher.tokens(in: #"-"first last$""#), [#"-"first last$""#])
    }

    func testDuplicateTranslationSectionsAreMerged() throws {
        let data = Data(#"""
        {"data":[
            {"namespace":"artist","data":{"one":{"name":"Old"}}},
            {"namespace":"artist","data":{"one":{"name":"New"},"two":{"name":"Two"}}},
            {"namespace":"other","data":{"one":{"name":"Other"}}}
        ]}
        """#.utf8)
        let translations = try JSONDecoder().decode(EhTagTranslationDatabaseResponse.self, from: data).tagTranslations
        XCTAssertEqual(translations.count, 3)
        XCTAssertEqual(translations["artistone"]?.value, "New")
        XCTAssertEqual(translations["otherone"]?.value, "Other")
    }

    @MainActor func testLateTagDownloadCannotOverwriteCustomImportInAnotherWindow() async {
        var state = SettingReducer.State()
        let old = SettingReducer.TagRequest.download(UUID())
        state.tagRequest = old
        state.tagTranslatorLoadingState = .loading
        let custom = TagTranslator(hasCustomTranslations: true, translations: [
            "languagechinese": translation(key: "chinese", value: "Custom")
        ])
        let store = TestStore(initialState: state) { SettingReducer() }
        await store.send(.tagTranslatorChanged(custom)) {
            $0.tagTranslator = custom
            $0.tagRequest = nil
            $0.tagTranslatorLoadingState = .idle
        }
        await store.send(.fetchTagTranslatorDone(old, .success(.init(language: .english))))
        await store.send(.fetchTagTranslatorDone(old, .failure(.networkingFailed)))
    }

    @MainActor func testUpToDateTagDictionaryIsNotAnError() async {
        var state = SettingReducer.State()
        let request = SettingReducer.TagRequest.download(UUID())
        state.tagRequest = request
        state.tagTranslatorLoadingState = .loading
        let store = TestStore(initialState: state) { SettingReducer() }
        await store.send(.fetchTagTranslatorDone(request, .failure(.noUpdates))) {
            $0.tagRequest = nil
            $0.tagTranslatorLoadingState = .idle
        }
    }

    func testSuggestionAcceptsTrailingWhitespaceButNotStaleText() throws {
        let suggestion = try XCTUnwrap(TagSuggestionEngine.suggestions(
            for: "title 中文  ",
            translations: ["languagechinese": translation(key: "chinese", value: "中文")]
        ).first)
        XCTAssertEqual(TagSuggestionEngine.completing("title 中文  ", with: suggestion), "title l:chinese$ ")
        XCTAssertEqual(TagSuggestionEngine.completing("title 日本語  ", with: suggestion), "title 日本語  ")
    }

    func testSeparatesAdjacentCompletedTagsWithoutSplittingQuotedWords() {
        XCTAssertEqual(
            TagSuggestionEngine.normalizedText("l:chinese$a:\"first artist$\"o:color$"),
            "l:chinese$ a:\"first artist$\" o:color$"
        )
        XCTAssertEqual(
            TagSuggestionEngine.normalizedText("a:\"name$ inside\"l:japanese$"),
            "a:\"name$ inside\" l:japanese$"
        )
    }

    func testResumingTagSearchAddsExactlyOneSeparator() {
        for text in ["l:chinese$", "language:chinese", "a:\"first artist$\""] {
            XCTAssertEqual(TagSuggestionEngine.textForContinuedEditing(text), text + " ")
            XCTAssertEqual(TagSuggestionEngine.textForContinuedEditing(text + " "), text + " ")
        }
        for text in ["", "l:", "a:\"unfinished name", "part of a title"] {
            XCTAssertEqual(TagSuggestionEngine.textForContinuedEditing(text), text)
        }
    }

    func testSuggestsAndCompletesSecondTagWhenSeparatorWasMissing() throws {
        let suggestion = try XCTUnwrap(TagSuggestionEngine.suggestions(
            for: "a:example$中文",
            translations: ["languagechinese": translation(key: "chinese", value: "中文")]
        ).first)
        XCTAssertEqual(
            TagSuggestionEngine.completing("a:example$中文", with: suggestion),
            "a:example$ l:chinese$ "
        )
    }

    func testMatchesTranslatedValueAndLimitsSuggestions() {
        let translations = [
            "languagechinese": translation(key: "chinese", value: "中文"),
            "languagechinese simplified": translation(
                key: "chinese simplified",
                value: "中文简体"
            ),
            "languagechinese traditional": translation(
                key: "chinese traditional",
                value: "中文繁体"
            ),
            "languagetranslated": translation(
                key: "translated",
                value: "中文翻译"
            ),
            "languagetranslated rewrite": translation(
                key: "translated rewrite",
                value: "中文改写"
            ),
            "languagechinese text": translation(
                key: "chinese text",
                value: "中文文本"
            )
        ]

        let suggestions = TagSuggestionEngine.suggestions(
            for: "中文",
            translations: translations,
            maximumCount: 5
        )

        XCTAssertEqual(suggestions.count, 5)
        XCTAssertEqual(suggestions.first?.tag.searchKeyword, "l:chinese$")
    }

    func testCompletesOnlyTheUnfinishedSuffix() throws {
        let suggestion = try XCTUnwrap(
            TagSuggestionEngine.suggestions(
                for: "中文",
                translations: [
                    "languagechinese": translation(
                        key: "chinese",
                        value: "中文"
                    )
                ],
                maximumCount: 3
            ).first
        )

        XCTAssertEqual(
            TagSuggestionEngine.completing(
                "a:example$ 中文",
                with: suggestion
            ),
            "a:example$ l:chinese$ "
        )
    }

    func testDoesNotSuggestAfterAnExactTagIsComplete() {
        let suggestions = TagSuggestionEngine.suggestions(
            for: "l:chinese$",
            translations: [
                "languagechinese": translation(
                    key: "chinese",
                    value: "中文"
                )
            ],
            maximumCount: 3
        )

        XCTAssertTrue(suggestions.isEmpty)
    }

    private func translation(key: String, value: String) -> TagTranslation {
        .init(
            namespace: .language,
            key: key,
            value: value,
            description: nil,
            linksString: nil
        )
    }
}

@MainActor
final class SearchQueryEditingTests: XCTestCase {
    func testBlankSubmissionDoesNotNavigateOrReplacePreviousQuery() async {
        var initial = SearchRootReducer.State()
        initial.historyKeywords = ["Previous"]
        initial.searchState.lastKeyword = "Previous"
        let store = TestStore(initialState: initial) { SearchRootReducer() }
        await store.send(.submitSearch(""))
        await store.send(.submitSearch(" \n\t"))
        await store.send(.search(.fetchGalleries("   ")))
    }

    func testEditingQueryDoesNotChangeCommittedSearch() async {
        var initial = SearchReducer.State()
        initial.keyword = "l:chinese$"
        initial.lastKeyword = initial.keyword
        let store = TestStore(initialState: initial) { SearchReducer() }
        await store.send(.binding(.set(\.keyword, "l:chinese$ a:example$"))) {
            $0.keyword = "l:chinese$ a:example$"
        }
        XCTAssertEqual(store.state.lastKeyword, "l:chinese$")
    }

    func testEmptySearchClearsPreviousResultsAndOldResponsesAreIgnored() async {
        var initial = SearchReducer.State()
        initial.results.replace([gallery])
        initial.loadingState = .loading
        initial.requestRevision = 2
        let store = TestStore(initialState: initial) { SearchReducer() }
        await store.send(.fetchMoreGalleriesDone(.success((.init(), [gallery])), revision: 1))
        await store.send(.fetchGalleriesDone(.success((.init(), [])), revision: 2)) {
            $0.results.replace([])
            $0.loadingState = .failed(.notFound)
        }
    }

    func testWatchedEditsKeepQueryAndRejectOldPages() async {
        var state = WatchedReducer.State()
        state.galleries = [gallery]
        state.pagination.reset(filter: Filter(), keyword: "old")
        state.pagination.reset(filter: Filter(), keyword: "current")
        state.loadingState = .loading
        let store = TestStore(initialState: state) { WatchedReducer() }
        await store.send(.binding(.set(\.keyword, "unfinished"))) {
            $0.keyword = "unfinished"
        }
        XCTAssertEqual(store.state.pagination.keyword, "current")
        await store.send(.fetchGalleriesDone(.failure(.parseFailed), revision: 1))
        await store.send(.fetchMoreGalleriesDone(.success((.init(), [gallery])), revision: 1))
        await store.send(.fetchGalleriesDone(.success((.init(), [])), revision: 2)) {
            $0.galleries = []
            $0.loadingState = .failed(.notFound)
        }
    }

    func testEmptyFrontpageReplacesResultsAndExpiredResponsesDoNothing() async {
        var state = FrontpageReducer.State()
        state.galleries = [gallery]
        state.pagination.reset(filter: Filter())
        state.loadingState = .loading
        let store = TestStore(initialState: state) { FrontpageReducer() }
        await store.send(.fetchMoreGalleriesDone(.failure(.parseFailed), revision: 0))
        await store.send(.fetchGalleriesDone(.success((.init(), [])), revision: 1)) {
            $0.galleries = []
            $0.loadingState = .failed(.notFound)
        }
    }

    func testServerCursorCrossesEmptyPagesAndStopsOnCycle() {
        var pagination = GalleryCursorPagination()
        pagination.reset(filter: Filter())
        pagination.advance(to: .init(nextGalleryID: "42", isNextButtonEnabled: true), fallbackID: "50")
        XCTAssertEqual(pagination.nextID, "42")
        pagination.advance(to: .init(nextGalleryID: "25", isNextButtonEnabled: true), fallbackID: nil)
        XCTAssertEqual(pagination.nextID, "25")
        pagination.advance(to: .init(nextGalleryID: "42", isNextButtonEnabled: true), fallbackID: nil)
        XCTAssertNil(pagination.nextID)
        XCTAssertFalse(pagination.page.hasNextPage())
        pagination.reset(filter: Filter())
        pagination.advance(to: .init(isNextButtonEnabled: true), fallbackID: "42")
        XCTAssertEqual(pagination.nextID, "42")
    }

    func testNumericToplistPaginationAndOutdatedReply() async throws {
        let document = try Kanna.HTML(
            html: "<table class='ptt'><tr><td class='ptds'>1</td><td><a>2</a></td></tr></table>",
            encoding: .utf8
        )
        let page = Parser.parsePageNum(doc: document)
        XCTAssertTrue(page.hasNextPage())
        XCTAssertFalse(PageNumber(current: 1, maximum: 1).hasNextPage())
        var state = ToplistsReducer.State()
        state.revisions[.yesterday] = 2
        state.rawGalleries[.yesterday] = [gallery]
        state.rawPageNumber[.yesterday] = page
        let store = TestStore(initialState: state) { ToplistsReducer() }
        await store.send(.fetchGalleriesDone(.yesterday, .success((.init(), [])), revision: 1))
        await store.send(.fetchMoreGalleriesDone(.yesterday, .success((page, [])), revision: 2)) {
            $0.rawFooterLoadingState[.yesterday] = .failed(.parseFailed)
        }
    }

    func testDetailSearchKeepsCommittedQueryAndClearsEmptyResults() async {
        var initial = DetailSearchReducer.State()
        initial.keyword = "l:chinese$"
        initial.lastKeyword = initial.keyword
        initial.results.replace([gallery])
        initial.requestRevision = 2
        let store = TestStore(initialState: initial) { DetailSearchReducer() }
        await store.send(.binding(.set(\.keyword, "l:chinese$ a:example$"))) {
            $0.keyword = "l:chinese$ a:example$"
        }
        await store.send(.fetchMoreGalleriesDone(.success((.init(), [gallery])), revision: 1))
        await store.send(.fetchGalleriesDone(.success((.init(), [])), revision: 2)) {
            $0.results.replace([])
            $0.loadingState = .failed(.notFound)
        }
        XCTAssertEqual(store.state.lastKeyword, "l:chinese$")
    }

    func testEmptyPaginationStopsWhenServerCursorDoesNotAdvance() async {
        var initial = SearchReducer.State()
        let page = PageNumber(nextGalleryID: "10", isNextButtonEnabled: true)
        initial.results.replace([gallery], page: page)
        initial.footerLoadingState = .loading
        let store = TestStore(initialState: initial) { SearchReducer() } withDependencies: {
            $0.databaseClient = .noop
        }
        await store.send(.fetchMoreGalleriesDone(.success((page, [])))) {
            $0.footerLoadingState = .failed(.parseFailed)
        }
        var detailInitial = DetailSearchReducer.State()
        detailInitial.results = initial.results
        detailInitial.footerLoadingState = .loading
        let detailStore = TestStore(initialState: detailInitial) { DetailSearchReducer() } withDependencies: {
            $0.databaseClient = .noop
        }
        await detailStore.send(.fetchMoreGalleriesDone(.success((page, [])))) {
            $0.footerLoadingState = .failed(.parseFailed)
        }
    }

    private var gallery: Gallery {
        .init(gid: "1", token: "token", title: "Previous result", rating: 4, tags: [],
              category: .manga, uploader: nil, pageCount: 10, postedDate: .distantPast,
              coverURL: nil, galleryURL: nil)
    }
}

final class DownloadGroupTests: XCTestCase {
    func testMovingRenamingAndDeletingGroupsPreservesGalleryMembership() throws {
        var library = DownloadGroupLibrary()
        let first = UUID(), second = UUID()
        try library.apply(.create(first, " Reading "))
        try library.apply(.create(second, "Finished"))
        try library.apply(.assign(["1", "2"], first))
        try library.apply(.rename(first, "Read Later"))
        XCTAssertEqual(library.groups.first?.name, "Read Later")
        XCTAssertEqual(library.assignments, ["1": first, "2": first])
        try library.apply(.assign(["2"], second))
        XCTAssertTrue(DownloadGroupFilter.group(first).includes("1", in: library))
        XCTAssertFalse(DownloadGroupFilter.group(first).includes("2", in: library))
        try library.apply(.delete(first))
        XCTAssertTrue(DownloadGroupFilter.ungrouped.includes("1", in: library))
        XCTAssertEqual(library.assignments, ["2": second])
        try library.apply(.assign(["2"], nil))
        XCTAssertTrue(library.assignments.isEmpty)
        XCTAssertTrue(DownloadGroupFilter.all.includes("3", in: library))
    }

    func testRejectsEmptyDuplicateAndStaleDestinations() throws {
        var library = DownloadGroupLibrary()
        try library.apply(.create(UUID(), "Reading"))
        for name in ["", "  \n", String(repeating: "a", count: 81)] {
            XCTAssertThrowsError(try library.apply(.create(UUID(), name))) {
                XCTAssertEqual($0 as? DownloadGroupError, .invalidName)
            }
        }
        XCTAssertThrowsError(try library.apply(.create(UUID(), " reading "))) {
            XCTAssertEqual($0 as? DownloadGroupError, .duplicateName)
        }
        XCTAssertThrowsError(try library.apply(.assign(["1"], UUID()))) {
            XCTAssertEqual($0 as? DownloadGroupError, .missingGroup)
        }
        XCTAssertEqual(library.groups.count, 1)
        XCTAssertTrue(library.assignments.isEmpty)
    }

    func testPersistsMembershipAndNotifiesOtherWindows() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("groups.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = DownloadGroupStore(fileURL: url)
        var stream = await store.updates().makeAsyncIterator()
        let initial = await stream.next()
        XCTAssertEqual(initial, .success(.init()))
        let id = UUID()
        try await store.mutate(.create(id, "Offline"))
        let created = await stream.next()
        XCTAssertEqual(try created?.get().groups.first?.name, "Offline")
        try await store.mutate(.assign(["123", "456"], id))
        let moved = await stream.next()
        XCTAssertEqual(try moved?.get().assignments.count, 2)
        let reloaded = try await DownloadGroupStore(fileURL: url).snapshot()
        XCTAssertEqual(reloaded, try moved?.get())
    }

    func testConcurrentAssignmentsDoNotOverwriteEachOther() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("groups.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = DownloadGroupStore(fileURL: url)
        let id = UUID()
        try await store.mutate(.create(id, "Library"))
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            for index in 0..<20 {
                tasks.addTask { try await store.mutate(.assign([String(index)], id)) }
            }
            try await tasks.waitForAll()
        }
        let reloaded = try await DownloadGroupStore(fileURL: url).snapshot()
        XCTAssertEqual(reloaded.assignments.count, 20)
    }

    func testUnreadableMetadataIsNotOverwritten() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data("invalid metadata".utf8)
        try original.write(to: url)
        let store = DownloadGroupStore(fileURL: url)
        do {
            try await store.mutate(.create(UUID(), "New"))
            XCTFail("Unreadable metadata must block writes")
        } catch {
            XCTAssertEqual(error as? DownloadGroupError, .storage)
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testFailedSaveDoesNotPublishUnsavedGroup() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        try Data().write(to: parent)
        let store = DownloadGroupStore(fileURL: parent.appendingPathComponent("groups.json"))
        do {
            try await store.mutate(.create(UUID(), "Unsaved"))
            XCTFail("A file cannot be used as the parent directory")
        } catch {
            XCTAssertEqual(error as? DownloadGroupError, .storage)
        }
        let snapshot = try await store.snapshot()
        XCTAssertTrue(snapshot.groups.isEmpty)
    }

    @MainActor
    func testDeletingSelectedGroupReturnsToAllDownloads() async throws {
        let id = UUID()
        var initial = CacheReducer.State()
        try initial.groups.apply(.create(id, "Selected"))
        initial.groupFilter = .group(id)
        let store = TestStore(initialState: initial) { CacheReducer() }
        await store.send(.groupsUpdated(.success(.init()))) {
            $0.groups = .init()
            $0.hasLoadedGroups = true
            $0.groupFilter = .all
        }
    }

    @MainActor
    func testFailedMutationKeepsExistingGroupState() async {
        var initial = CacheReducer.State()
        initial.hasLoadedGroups = true
        let store = TestStore(initialState: initial) { CacheReducer() } withDependencies: {
            $0.downloadGroupsClient.mutate = { _ in throw DownloadGroupError.storage }
        }
        await store.send(.mutateGroups(.create(UUID(), "New"))) { $0.isSavingGroups = true }
        await store.receive(\.groupMutationFinished) {
            $0.isSavingGroups = false
            $0.groupError = .storage
        }
        XCTAssertTrue(store.state.groups.groups.isEmpty)
    }

    func testDownloadsAndGroupsAreLocalizedInEverySupportedLanguage() throws {
        for language in ["en", "de", "ja", "ko", "zh-Hans", "zh-Hant", "zh-Hant-HK", "zh-Hant-TW"] {
            let path = try XCTUnwrap(Bundle.main.path(
                forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language
            ))
            let strings = try XCTUnwrap(PropertyListSerialization.propertyList(
                from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil
            ) as? [String: String])
            for key in ["download_groups.manage", "download_groups.move", "download_groups.error.storage"] {
                XCTAssertFalse(try XCTUnwrap(strings[key]).isEmpty, "\(language): \(key)")
            }
            XCTAssertNotEqual(strings["cache_view.title.cache"], strings["general_setting_view.section.title.caches"])
        }
    }
}

final class DownloadGroupPresentationTests: XCTestCase {
    @MainActor
    func testDownloadGroupViewsFitCurrentDevice() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        var state = CacheReducer.State()
        state.hasLoadedGroups = true
        state.hasStartedObservation = true
        let groupID = UUID()
        try state.groups.apply(.create(groupID, "Reading Later"))
        try state.groups.apply(.create(UUID(), "A longer group name for collected editions"))
        let gallery = Gallery(
            gid: "1", token: "token", title: "Collected edition volume one", rating: 4,
            tags: [], category: .manga, uploader: nil, pageCount: 2,
            postedDate: .distantPast, coverURL: nil, galleryURL: nil
        )
        let detail = GalleryDetail(
            gid: "1", title: gallery.title, isFavorited: false, visibility: .yes,
            rating: 4, userRating: 0, ratingCount: 1, category: .manga,
            language: .english, uploader: "Author", postedDate: .distantPast,
            coverURL: nil, favoritedCount: 0, pageCount: 2,
            sizeCount: 2, sizeType: "MB", torrentCount: 0
        )
        state.items = [GalleryCacheItem(
            gallery: gallery, detail: detail, folderName: "Test", pageCount: 2,
            createdDate: .distantPast, status: .completed, imageQuality: .standard,
            updatedDate: .distantPast, byteCount: 100, pageFiles: [1: "1.jpg", 2: "2.jpg"],
            remoteImageURLs: [:], originalImageURLs: [:]
        )]
        try state.groups.apply(.assign(["1"], groupID))
        let store = Store(initialState: state) { CacheReducer() }
        let views: [(String, AnyView)] = [
            ("Download group manager", AnyView(DownloadGroupManagerView(store: store))),
            ("Download group destinations", AnyView(DownloadGroupMoveView(store: store, initialSelection: ["1"]))),
            ("Download group selection", AnyView(DownloadGroupMoveView(store: store, initialSelection: nil))),
            ("Download group manager large text", AnyView(DownloadGroupManagerView(store: store)
                .environment(\.dynamicTypeSize, .xxxLarge)))
        ]
        for (name, view) in views {
            let host = UIHostingController(rootView: view)
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertGreaterThan(host.view.bounds.width, 300)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

final class ReaderToolbarTests: XCTestCase {
    @Observable
    final class ReaderFixture {
        var galleryID: String?
        var setting = Setting()
    }

    @MainActor
    func testReaderChromeIgnoresShelfTint() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        var initial = ReadingReducer.State()
        initial.gallery.pageCount = 59
        initial.showsPanel = true
        initial.readingProgress = 42
        let store = Store(initialState: initial) {
            Reduce<ReadingReducer.State, ReadingReducer.Action> { _, _ in .none }
        }
        let host = UIHostingController(rootView: GeometryReader { proxy in
            ReadingView(store: store, gid: "reader-tint", setting: .constant(.init()), blurRadius: 0)
                .environment(\.windowSize, proxy.size)
                .tint(.blue)
        })
        window.rootViewController = host
        window.makeKeyAndVisible()

        func controls(_ view: UIView) -> [UIControl] {
            [view as? UIControl].compactMap { $0 } + view.subviews.flatMap { controls($0) }
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            try await Task.sleep(for: .milliseconds(600))
            let buttons = controls(host.view)
            let slider = try XCTUnwrap(buttons.compactMap { $0 as? UISlider }.first)
            let menu = try XCTUnwrap(buttons.filter(\.showsMenuAsPrimaryAction).max {
                $0.convert($0.bounds, to: window).midX < $1.convert($1.bounds, to: window).midX
            })
            // Glass can adapt to the page behind it, but must not inherit the shelf's blue.
            for tint in [menu.tintColor, slider.minimumTrackTintColor ?? slider.tintColor] {
                let color = CIColor(color: try XCTUnwrap(tint).resolvedColor(with: window.traitCollection))
                XCTAssertEqual(color.red, color.green, accuracy: 0.01)
                XCTAssertEqual(color.red, color.blue, accuracy: 0.01)
            }
            menu.performPrimaryAction()
            try await Task.sleep(for: .milliseconds(600))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                for layer in scene.windows where !layer.isHidden {
                    layer.drawHierarchy(in: layer.bounds, afterScreenUpdates: true)
                }
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = style == .dark ? "3.0 ReaderDark" : "3.0 ReaderLight"
            attachment.lifetime = .keepAlways
            add(attachment)
            menu.contextMenuInteraction?.dismissMenu()
        }
    }

    @MainActor
    func testReaderPanelsStayOpenOverFullScreenReader() async throws {
        @Bindable var fixture = ReaderFixture()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        var initial = DetailReducer.State()
        initial.readingState.showsPanel = true
        initial.readingState.gallery.pageCount = 8
        for page in 1...8 {
            initial.readingState.imageURLs[page] = URL(string: "https://gallery.invalid/image/\(page)")
        }
        let reducer = DetailReducer()
        let store = Store(initialState: initial) {
            Reduce<DetailReducer.State, DetailReducer.Action> { state, action in
                // Keep the real routes and page updates without starting network or database work.
                switch action {
                case .setNavigation, .reading(.setNavigation), .reading(.onWebImageSucceeded):
                    _ = reducer._reduce(into: &state, action: action)
                default:
                    break
                }
                return .none
            }
        }
        let host = UIHostingController(rootView: GeometryReader { proxy in
            NavigationStack {
                Color.clear.adaptiveGalleryDetail(selection: $fixture.galleryID, blurRadius: 0) { gid in
                    DetailView(
                        store: store, gid: gid, user: .init(), setting: $fixture.setting,
                        blurRadius: 0, tagTranslator: .init()
                    )
                }
            }
            .environment(\.windowSize, proxy.size)
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        fixture.galleryID = "1"
        try await Task.sleep(for: .milliseconds(800))
        let detail = DeviceUtil.isPad ? try XCTUnwrap(host.presentedViewController) : host
        store.send(.setNavigation(.reading()))
        try await Task.sleep(for: .milliseconds(800))
        let reader = try XCTUnwrap(detail.presentedViewController)
        let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let cases: [(ReadingReducer.Route, ReadingDirection)] = [
            (.readingSetting, .rightToLeft), (.pages, .vertical), (.pages, .rightToLeft), (.readingSetting, .vertical)
        ]
        for (route, direction) in cases {
            let originalHit = try XCTUnwrap(window.hitTest(center, with: nil))
            store.send(.reading(.setNavigation(route)))
            try await Task.sleep(for: .seconds(1))
            let container = DeviceUtil.isPad ? reader : try XCTUnwrap(reader.presentedViewController)
            let panel = try XCTUnwrap(settingsBar(in: container.view))
            if route == .pages {
                XCTAssertEqual(panel.topItem?.title, L10n.Localizable.Books.overview)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "3.0 ReaderPages-\(direction)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            fixture.setting.readingDirection = direction
            store.send(.reading(.setNavigation(.hud)))
            for page in 1...8 {
                let url = try XCTUnwrap(store.readingState.imageURLs[page])
                store.send(.reading(.onWebImageSucceeded(page, url, store.readingState.forceRefreshID)))
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(store.readingState.route, route)
                XCTAssertTrue(detail.presentedViewController === reader)
                if DeviceUtil.isPad {
                    XCTAssertNil(reader.presentedViewController, "Panels must not start another presentation")
                } else {
                    XCTAssertTrue(reader.presentedViewController === container)
                }
                XCTAssertTrue(settingsBar(in: container.view) === panel)
                XCTAssertNotNil(panel.window)
                XCTAssertFalse(window.hitTest(center, with: nil) === originalHit)
            }
            store.send(.reading(.setNavigation(nil)))
            for _ in 0..<25 {
                if panel.window == nil && reader.presentedViewController == nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertNil(panel.window)
            XCTAssertNil(reader.presentedViewController)
            XCTAssertTrue(detail.presentedViewController === reader)
            XCTAssertNotNil(window.hitTest(center, with: nil))
        }
        store.send(.setNavigation(nil))
        try await Task.sleep(for: .milliseconds(650))
        fixture.galleryID = nil
        try await Task.sleep(for: .milliseconds(650))
    }

    @MainActor
    private func settingsBar(in view: UIView) -> UINavigationBar? {
        if let nav = view as? UINavigationBar { return nav }
        for child in view.subviews {
            if let nav = settingsBar(in: child) { return nav }
        }
        return nil
    }

    private struct MeasureButton: ButtonStyle {
        let record: (CGRect) -> Void

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: { frame in
                if frame.height == 44 { record(frame) }
            }
        }
    }

    @MainActor
    func testCloseButtonOnlyReservesVisibleWindowControls() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        var sizes = [window.bounds.size]
        if DeviceUtil.isPad {
            sizes.append(CGSize(width: 1158, height: 756))
            sizes.append(CGSize(width: 320 - 64, height: 600))
        }
        for size in sizes {
            var closeFrame: CGRect?
            var firstToolFrame: CGRect?
            var expectedLeading: CGFloat?
            let host = UIHostingController(rootView: GeometryReader { proxy in
                ControlPanel(
                    showsPanel: .constant(true), showsSliderPreview: .constant(false),
                    sliderValue: .constant(1), setting: .constant(Setting()),
                    textMode: .constant(.off), targetLanguage: .constant(""), autoPlayPolicy: .constant(.off),
                    range: 1...61, previewURLs: [:], showPages: {}, bookmarked: false,
                    dismissAction: {}, navigateSettingAction: {},
                    reloadAllImagesAction: {}, retryAllFailedImagesAction: {}, fetchPreviewURLsAction: { _ in }
                )
                .environment(\.windowSize, proxy.size)
                .buttonStyle(MeasureButton { frame in
                    if frame.width == 44 { closeFrame = frame }
                    if frame.width == 40 { firstToolFrame = frame }
                })
                .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .global).minX + (DeviceUtil.isPad ? $0.containerCornerInsets.topLeading.width : 0)
                } action: { expectedLeading = $0 + 12 }
            }
            .background(Color.gray.ignoresSafeArea())
            .environment(\.layoutDirection, .leftToRight))
            root.addChild(host)
            host.view.frame = CGRect(origin: .zero, size: size)
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
            try await Task.sleep(for: .milliseconds(350))
            let top = CGRect(x: 0, y: 0, width: size.width, height: 128)
            let screenshot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: top).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            })
            screenshot.name = "Reader toolbar \(Int(size.width))"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            XCTAssertEqual(try XCTUnwrap(closeFrame).minX, try XCTUnwrap(expectedLeading), accuracy: 0.5)
            // Vertical reading uses three 40pt controls with 4pt glass margins.
            XCTAssertEqual(try XCTUnwrap(firstToolFrame).minX + 3 * 40 + 4, size.width - 12, accuracy: 0.5)
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
    }
}

final class ReadingImageRetryRouteTests: XCTestCase {
    func testFetchesImageURLWhenThePageHasNoURL() {
        XCTAssertEqual(ReadingImageRetryRoute(imageURL: nil), .fetch)
    }

    func testRefreshesImageURLWhenThePageHasAnExistingURL() {
        XCTAssertEqual(
            ReadingImageRetryRoute(
                imageURL: URL(string: "https://example.com/image.jpg")
            ),
            .refetch
        )
    }
}

final class ReadingPageIndexMapperTests: XCTestCase {
    func testLogicalPageSurvivesSingleDualSingleLayoutChanges() {
        let handler = PageHandler()
        var state = ReadingReducer.State()
        state.gallery.pageCount = 51
        var setting = Setting()
        setting.enablesDualPageMode = true
        for direction in [ReadingDirection.leftToRight, .rightToLeft, .vertical] {
            setting.readingDirection = direction
            for exceptCover in [false, true] {
                setting.exceptCover = exceptCover
                for page in 1...state.gallery.pageCount {
                    for landscape in [false, true, false] {
                        let layout = handler.spreads(count: state.gallery.pageCount, setting: setting,
                                                     landscape: landscape, wide: [7, 22])
                        let index = layout.index(page)
                        let first = layout.starts[index]
                        XCTAssertTrue((first...layout.last(first)).contains(page))
                        if !landscape { XCTAssertEqual(index, page - 1) }
                    }
                }
            }
        }
    }

    func testKeepsLogicalOrderForLeftToRightReading() {
        XCTAssertEqual(
            ReadingPageIndexMapper.displayIndex(
                forLogicalIndex: 2,
                itemCount: 5,
                isReversed: false
            ),
            2
        )
        XCTAssertEqual(
            ReadingPageIndexMapper.logicalIndex(
                forDisplayIndex: 2,
                itemCount: 5,
                isReversed: false
            ),
            2
        )
    }

    func testMirrorsLogicalOrderForRightToLeftReading() {
        XCTAssertEqual(
            ReadingPageIndexMapper.displayIndex(
                forLogicalIndex: 0,
                itemCount: 5,
                isReversed: true
            ),
            4
        )
        XCTAssertEqual(
            ReadingPageIndexMapper.logicalIndex(
                forDisplayIndex: 3,
                itemCount: 5,
                isReversed: true
            ),
            1
        )
    }

    func testClampsExternalPageUpdatesToAvailableItems() {
        XCTAssertEqual(ReadingPageIndexMapper.clamped(-1, itemCount: 5), 0)
        XCTAssertEqual(ReadingPageIndexMapper.clamped(8, itemCount: 5), 4)
        XCTAssertEqual(ReadingPageIndexMapper.clamped(1, itemCount: 0), 0)
    }
}

final class ReadingImageLoadRequestGateTests: XCTestCase {
    func testCancelledRequestCannotReportACompletion() {
        var gate = ReadingImageLoadRequestGate()
        let requestID = gate.begin()

        gate.cancel()

        XCTAssertFalse(gate.complete(requestID))
        XCTAssertNil(gate.activeRequestID)
    }

    func testStaleCompletionCannotClearTheCurrentRequest() {
        var gate = ReadingImageLoadRequestGate()
        let staleRequestID = gate.begin()
        let currentRequestID = gate.begin()

        XCTAssertFalse(gate.complete(staleRequestID))
        XCTAssertEqual(gate.activeRequestID, currentRequestID)
        XCTAssertTrue(gate.complete(currentRequestID))
        XCTAssertNil(gate.activeRequestID)
    }
}

final class ReadingReloadStateTests: XCTestCase {
    @MainActor
    func testMPVKeyRequestIsSharedAcrossBatchesAndLateThumbnailsAreIgnored() {
        let mpv = URL(string: "https://gallery.invalid/mpv/1")!
        var state = ReadingReducer.State()
        state.gallery = Gallery(gid: "123", token: "", title: "Test", rating: 4, tags: [], category: .manga,
                                pageCount: 120, postedDate: .distantPast, coverURL: nil, galleryURL: mpv)
        let revision = state.forceRefreshID
        let keys = Dictionary(uniqueKeysWithValues: (1...120).map { ($0, "key") })
        var keyRequests = [Int]()
        var thumbnailRequests = [Int]()
        var pages = [Int]()
        let reducer = ReadingReducer()
        let store = Store(initialState: state) {
            Reduce<ReadingReducer.State, ReadingReducer.Action> { state, action in
                let effect = reducer._reduce(into: &state, action: action)
                switch action {
                case .fetchThumbnailURLs(let index): thumbnailRequests.append(index)
                case .fetchMPVKeys(let index, _): keyRequests.append(index)
                case .fetchMPVImageURL(let index, _): pages.append(index)
                default: return effect
                }
                return .none
            }
        } withDependencies: { $0.urlClient = .live }
        store.send(.fetchImageURLs(40))
        store.send(.fetchImageURLs(41))
        store.send(.fetchThumbnailURLsDone(40, .success([40: mpv]), revision: revision))
        store.send(.fetchThumbnailURLsDone(41, .success([41: mpv]), revision: revision))
        store.send(.fetchImageURLs(100))
        XCTAssertEqual(keyRequests, [40])
        XCTAssertEqual(thumbnailRequests, [40, 41])
        store.send(.fetchMPVKeysDone(41, .failure(.networkingFailed), revision: revision))
        XCTAssertEqual(store.mpvKeyRequestIndex, 40)
        store.send(.fetchMPVKeysDone(40, .success(("mpv", keys)), revision: revision))
        XCTAssertEqual(pages.sorted(), [40, 41, 100])
        XCTAssertTrue(store.pendingImageIndices.isEmpty)
        XCTAssertEqual(store.imageURLLoadingStates[39], .idle)
        XCTAssertEqual(store.imageURLLoadingStates[42], .idle)
        store.send(.fetchThumbnailURLsDone(41, .failure(.networkingFailed), revision: revision))
        XCTAssertEqual(store.imageURLLoadingStates[41], .loading)
        store.send(.fetchThumbnailURLsDone(100, .success([100: mpv]), revision: revision))
        XCTAssertEqual(keyRequests, [40])
        XCTAssertEqual(pages.count, 3)
    }

    @MainActor
    func testMPVPrefetchIncludesLoadingNeighborsAndStopReleasesThem() {
        let reducer = ReadingReducer()
        var state = ReadingReducer.State()
        state.gallery.pageCount = 40
        state.mpvKeyRequestIndex = 2
        state.pendingImageIndices = [2]
        state.imageURLLoadingStates = Dictionary(uniqueKeysWithValues: (1...40).map { ($0, .loading) })
        _ = reducer._reduce(into: &state, action: .prefetchImages(2, 5))
        XCTAssertEqual(state.pendingImageIndices, Set(1...6))
        let revision = state.forceRefreshID
        _ = reducer._reduce(into: &state, action: .stopLoading)
        XCTAssertTrue(state.pendingImageIndices.isEmpty)
        XCTAssertNil(state.mpvKeyRequestIndex)
        XCTAssertTrue(state.imageURLLoadingStates.values.allSatisfy { $0 == .idle })
        let stopped = state
        _ = reducer._reduce(into: &state, action: .fetchMPVKeysDone(2, .failure(.networkingFailed), revision: revision))
        XCTAssertTrue(state == stopped)
    }

    @MainActor
    func testMPVRejectsIncompletePageMapAndReleasesAllWaitingBatches() {
        let reducer = ReadingReducer()
        var state = ReadingReducer.State()
        state.gallery.pageCount = 42
        let keys = Dictionary(uniqueKeysWithValues: (0..<42).map { ($0, "key") })
        for result: Result<(String, [Int: String]), AppError> in [
            .success(("mpv", keys)), .failure(.networkingFailed)
        ] {
            state.resetRemoteImageLoadingState()
            state.mpvKeyRequestIndex = 1
            state.pendingImageIndices = [1, 41, 42]
            state.imageURLs[41] = URL(fileURLWithPath: "/tmp/local.jpg")
            state.imageURLLoadingStates = [1: .loading, 2: .loading, 41: .idle, 42: .loading]
            let revision = state.forceRefreshID
            _ = reducer._reduce(into: &state, action: .fetchMPVKeysDone(1, result, revision: revision))
            XCTAssertNil(state.mpvKey)
            XCTAssertNil(state.mpvKeyRequestIndex)
            XCTAssertTrue(state.pendingImageIndices.isEmpty)
            XCTAssertEqual(state.imageURLLoadingStates[41], .idle)
            let error: AppError = (try? result.get()) == nil ? .networkingFailed : .notFound
            XCTAssertEqual(state.imageURLLoadingStates[1], .failed(error))
            XCTAssertEqual(state.imageURLLoadingStates[42], .failed(error))
            XCTAssertEqual(state.imageURLLoadingStates[2], .idle)
        }
    }

    @MainActor
    func testReloadDiscardsPreviousURLAndKeyResponses() {
        let reducer = ReadingReducer()
        let url = URL(string: "https://gallery.invalid/stale")!
        var state = ReadingReducer.State()
        state.gallery.pageCount = 2
        let old = state.forceRefreshID
        state.resetRemoteImageLoadingState()
        state.mpvKeyRequestIndex = 1
        state.previewLoadingStates[1] = .loading
        state.imageURLLoadingStates = [1: .loading, 2: .loading]
        state.pendingImageIndices = [1, 2]
        let responses: [(String, ReadingReducer.Action)] = [
            ("preview", .fetchPreviewURLsDone(1, .success([1: url]), revision: old)),
            ("thumbnail", .fetchThumbnailURLsDone(1, .failure(.networkingFailed), revision: old)),
            ("retry", .refetchNormalImageURLsDone(1, .success(([1: url], nil)), revision: old)),
            ("keys", .fetchMPVKeysDone(1, .success(("key", [1: "x", 2: "y"])), revision: old)),
            ("image", .fetchMPVImageURLDone(2, .success((url, url, "skip")), revision: old))
        ]
        for (name, action) in responses {
            var current = state
            _ = reducer._reduce(into: &current, action: action)
            XCTAssertTrue(current == state, name)
        }
        let revision = state.forceRefreshID
        state.mpvKeyRequestIndex = nil
        _ = reducer._reduce(into: &state, action: .fetchPreviewURLsDone(1, .success([1: url]), revision: revision))
        XCTAssertEqual(state.previewURLs[1], url)
        _ = reducer._reduce(into: &state, action: .fetchThumbnailURLsDone(1, .failure(.notFound), revision: revision))
        XCTAssertEqual(state.imageURLLoadingStates[1], .failed(.notFound))
        _ = reducer._reduce(into: &state, action: .refetchNormalImageURLsDone(
            1, .success(([1: url], nil)), revision: revision
        ))
        XCTAssertEqual(state.imageURLs[1], url)
        _ = reducer._reduce(into: &state, action: .fetchMPVImageURLDone(
            2, .success((url, url, "skip")), revision: revision
        ))
        XCTAssertEqual(state.imageURLs[2], url)
        XCTAssertEqual(state.mpvSkipServerIdentifiers[2], "skip")
    }

    @MainActor
    func testBatchSavesOriginalsOnlyForCurrentImageURLs() async {
        let reducer = ReadingReducer()
        let image = URL(string: "https://gallery.invalid/current")!
        let old = URL(string: "https://gallery.invalid/expired")!
        let original = URL(string: "https://gallery.invalid/original")!
        var state = ReadingReducer.State()
        state.gallery.pageCount = 4
        state.networkImageURLs = [1: image, 2: image, 3: image, 4: image]
        state.originalImageURLs = [1: original, 3: original, 4: original]
        let store = TestStore(initialState: state) {
            Reduce<ReadingReducer.State, ReadingReducer.Action> { state, action in
                if case .syncImageURLs = action { return .none }
                return reducer._reduce(into: &state, action: action)
            }
        }
        await store.send(.fetchNormalImageURLsDone(
            1, pages: [1: image, 2: image, 3: old], error: nil, revision: state.forceRefreshID
        ))
        await store.receive({ action in
            guard case .syncImageURLs(let images, let originals) = action else { return false }
            return images == [1: image, 2: image] && originals == [1: original]
        })
    }

    @MainActor
    func testLocalSnapshotsPreserveUnchangedSuccessAndRemoteFallback() {
        let reducer = ReadingReducer()
        let file = URL(fileURLWithPath: "/tmp/reader-local.jpg")
        let remote = URL(string: "https://gallery.invalid/remote")!
        let count = 1000
        let directory = UUID()
        var state = ReadingReducer.State()
        state.gallery.pageCount = count + 1
        state.networkImageURLs = [1: remote, count + 1: remote]
        state.imageURLs = state.networkImageURLs
        state.imageURLLoadingStates = [count + 1: .loading]
        var urls = Dictionary(uniqueKeysWithValues: (1...count).map { ($0, file) })
        var ids = Dictionary(uniqueKeysWithValues: (1...count).map { ($0, UUID()) })
        var durations = [Double]()
        for page in 1...6 {
            ids[page] = UUID()
            let snapshot = GalleryCacheImageSnapshot(directoryIdentifier: directory, pageIdentifiers: ids, urls: urls)
            let start = CFAbsoluteTimeGetCurrent()
            _ = reducer._reduce(into: &state, action: .cachedImageURLsUpdated(snapshot))
            if page > 1 { durations.append((CFAbsoluteTimeGetCurrent() - start) * 1000) }
            XCTAssertFalse(state.webImageLoadSuccessIndices.contains(page))
            state.webImageLoadSuccessIndices = Set(1...count)
        }
        print("ReaderURLs localPages=\(count) replaceOneMedianMS=\(durations.sorted()[2])")
        urls[1] = nil
        ids[1] = nil
        let next = GalleryCacheImageSnapshot(directoryIdentifier: directory, pageIdentifiers: ids, urls: urls)
        _ = reducer._reduce(into: &state, action: .cachedImageURLsUpdated(next))
        XCTAssertEqual(state.webImageLoadSuccessIndices, Set(2...count))
        XCTAssertEqual(state.imageURLs[1], remote)
        XCTAssertEqual(state.imageURLs[2], file)
        XCTAssertEqual(state.imageURLLoadingStates[1], .idle)
        XCTAssertEqual(state.imageURLLoadingStates[count], .idle)
        XCTAssertEqual(state.imageURLLoadingStates[count + 1], .loading)
        _ = reducer._reduce(into: &state, action: .cachedImageURLsUpdated(.empty))
        XCTAssertEqual(state.imageURLs, state.networkImageURLs)
        XCTAssertTrue(state.webImageLoadSuccessIndices.isEmpty)

        var localOnly = ReadingReducer.State()
        _ = reducer._reduce(into: &localOnly, action: .cachedImageURLsUpdated(next))
        XCTAssertEqual(localOnly.imageURLs, urls)
        XCTAssertEqual(localOnly.cachePageIdentifiers, ids)
        XCTAssertEqual(localOnly.imageURLLoadingStates.count, count - 1)
    }

    func testPageURLUpdatesKeepLocalOverridesAndUnrelatedOriginals() {
        let old = URL(string: "https://gallery.invalid/old")!
        let new = URL(string: "https://gallery.invalid/new")!
        let file = URL(fileURLWithPath: "/tmp/reader-local.jpg")
        for count in [300, 3000] {
            var state = ReadingReducer.State()
            let urls = Dictionary(uniqueKeysWithValues: (1...count).map { ($0, old) })
            state.updateImageURLs(urls, urls)
            state.imageURLs[1] = file
            var durations = [Double]()
            for iteration in 0...5 {
                let start = CFAbsoluteTimeGetCurrent()
                let url = iteration.isMultiple(of: 2) ? old : new
                for page in 1...200 {
                    state.updateImageURLs([page: url], [page: url])
                }
                if iteration > 0 { durations.append((CFAbsoluteTimeGetCurrent() - start) * 1000) }
            }
            print("ReaderURLs pages=\(count) updates=200 medianMS=\(durations.sorted()[2])")
            XCTAssertEqual(state.imageURLs[1], file)
            XCTAssertEqual(state.networkImageURLs[1], new)
            XCTAssertEqual(state.imageURLs[200], new)
            XCTAssertEqual(state.originalImageURLs[200], new)
            XCTAssertEqual(state.originalImageURLs[count], old)
            XCTAssertEqual(state.imageURLs.count, count)
        }
    }

    @MainActor
    func testPageCanRenderBeforeBatchFinishesAndIgnoresOldRequests() async {
        var state = ReadingReducer.State()
        state.gallery.pageCount = 2
        state.imageURLLoadingStates = [1: .loading, 2: .loading]
        let url = URL(string: "https://gallery.invalid/image/1")!
        let revision = state.forceRefreshID
        let store = TestStore(initialState: state) { ReadingReducer() }
        let page = GalleryPageDownloader.ResolvedPage(index: 1, image: url, original: nil)
        await store.send(.resolvedPage(page, revision: UUID()))
        await store.send(.resolvedPage(page, revision: revision)) {
            $0.imageURLs[1] = url
            $0.networkImageURLs[1] = url
            $0.imageURLLoadingStates[1] = .idle
        }
        await store.send(.onWebImageSucceeded(1, url, UUID()))
        await store.send(.onWebImageSucceeded(1, url.appendingPathComponent("old"), revision))
        await store.send(.onWebImageSucceeded(1, url, revision)) {
            $0.webImageLoadSuccessIndices = [1]
        }
        await store.send(.onWebImageFailed(1, url, nil, UUID()))
        await store.send(.fetchNormalImageURLsDone(1, pages: [:], error: .networkingFailed, revision: UUID()))
        await store.send(.fetchNormalImageURLsDone(1, pages: [:], error: .networkingFailed, revision: revision)) {
            $0.imageURLLoadingStates[2] = .failed(.networkingFailed)
        }
    }

    @MainActor
    func testImageRevisionTracksFileReplacementsAndRemoteFallback() {
        var state = ReadingReducer.State()
        let local = URL(fileURLWithPath: "/tmp/replaced.jpg")
        state.imageURLs[1] = local
        state.cachePageIdentifiers[1] = UUID()
        let before = state.imageSources
        state.cachePageIdentifiers[1] = UUID()
        XCTAssertNotEqual(before.revision(1), state.imageSources.revision(1))
        func cell(_ sources: ReaderImageSources) -> PreviewGridCell {
            PreviewGridCell(index: 1, originalURL: local, revision: sources.revision(1), selectAction: {}, loadAction: {})
        }
        XCTAssertNotEqual(cell(before), cell(state.imageSources))
        state.imageURLs[1] = URL(string: "https://gallery.invalid/image/1")
        XCTAssertEqual(state.imageSources.revision(1), state.forceRefreshID)
    }

    func testWebPHeaderAtNonzeroDataOffset() {
        let data = Data("prefixRIFF0000WEBP".utf8).dropFirst(6)
        XCTAssertEqual(ReaderAnimatedImageFormat(data: data), .webP)
        XCTAssertNil(ReaderAnimatedImageFormat(data: data.dropLast()))
    }

    func testOnlyMissingPagesAreMarkedWhenResolvingTheLastBatch() {
        var state = ReadingReducer.State()
        state.gallery.pageCount = 44
        let remote = URL(string: "https://gallery.invalid/41")!
        let local = URL(fileURLWithPath: "/tmp/42.jpg")
        state.imageURLs = [41: remote, 42: local, 43: remote]
        state.imageURLLoadingStates = [41: .idle, 42: .idle, 43: .loading]
        XCTAssertEqual(state.missingIndices(inBatchOf: 44), [44])
        state.imageURLLoadingStates[44] = .loading
        state.pendingImageIndices = [1, 44]
        state.finishImageBatch(44, error: .networkingFailed)
        XCTAssertEqual(state.pendingImageIndices, [1])
        XCTAssertEqual(state.imageURLLoadingStates, [
            41: .idle, 42: .idle, 43: .loading, 44: .failed(.networkingFailed)
        ])
    }

    @MainActor
    func testLocalPageRemovalDoesNotReloadUnrelatedImages() async {
        var state = ReadingReducer.State()
        state.gallery.pageCount = 2
        let remote = URL(string: "https://gallery.invalid/1")!
        state.networkImageURLs = [1: remote]
        state.imageURLs = [1: remote, 2: URL(fileURLWithPath: "/tmp/2.jpg")]
        state.webImageLoadSuccessIndices = [2]
        let store = TestStore(initialState: state) { ReadingReducer() }
        await store.send(.cachedImageURLsUpdated(.empty)) {
            $0.imageURLs = [1: remote]
            $0.imageURLLoadingStates[2] = .idle
            $0.webImageLoadSuccessIndices = []
        }
    }

    @MainActor
    func testFailedOrReplacedLastPageCannotCompleteFromAnOldLoad() async {
        let remote = URL(string: "https://gallery.invalid/1")!
        let local = URL(fileURLWithPath: "/tmp/2.jpg")
        var state = ReadingReducer.State()
        state.gallery.pageCount = 2
        state.networkImageURLs = [1: remote]
        state.imageURLs = [1: remote, 2: local]
        state.imageURLLoadingStates = [1: .idle, 2: .idle]
        state.cachePageIdentifiers = [2: UUID()]
        state.webImageLoadSuccessIndices = [1, 2]
        let store = TestStore(initialState: state) { ReadingReducer() }
        let newID = UUID()
        let snapshot = GalleryCacheImageSnapshot(directoryIdentifier: nil, pageIdentifiers: [2: newID], urls: [2: local])
        await store.send(.cachedImageURLsUpdated(snapshot)) {
            $0.cachePageIdentifiers = [2: newID]
            $0.webImageLoadSuccessIndices = [1]
        }
        await store.send(.onWebImageFailed(1, remote, nil, state.forceRefreshID)) {
            $0.imageURLLoadingStates[1] = .failed(.webImageFailed)
            $0.webImageLoadSuccessIndices = []
        }
    }

    @MainActor
    func testMPVResumesAtRequestedPagesInsteadOfRestartingAtCover() async {
        var state = ReadingReducer.State()
        state.gallery.pageCount = 100
        state.mpvKeyRequestIndex = 63
        state.pendingImageIndices = [63, 64]
        state.imageURLLoadingStates = [63: .loading, 64: .loading]
        let keys = Dictionary(uniqueKeysWithValues: (1...100).map { ($0, "key") })
        let store = TestStore(initialState: state) { ReadingReducer() }
        await store.send(.fetchMPVKeysDone(63, .success(("mpv", keys)), revision: state.forceRefreshID)) {
            $0.mpvKeyRequestIndex = nil
            $0.mpvKey = "mpv"
            $0.mpvImageKeys = keys
            $0.pendingImageIndices = []
            $0.imageURLLoadingStates = [63: .idle, 64: .idle]
        }
        // The placeholder gallery has no numeric gid, so no live requests are made.
        for expected in [63, 64] {
            await store.receive({ action in
                guard case .fetchMPVImageURL(let index, false) = action else { return false }
                return index == expected
            })
        }
    }

    func testMissingGalleryMetadataDoesNotCrashTheReader() {
        var state = ReadingReducer.State()
        state.gallery.pageCount = 0
        XCTAssertEqual(PageHandler().spreads(count: state.gallery.pageCount, setting: Setting(),
                                             landscape: false, wide: []).starts, [])
        XCTAssertEqual(PreviewConfig.normal(rows: 0).pageNumber(index: 11), 1)
        XCTAssertFalse(URLClient.live.checkIfMPVURL(URL(string: "https://gallery.invalid/")))
    }

    func testReloadClearsRemoteLoadingStateAndKeepsLocalPages() {
        let localURL = URL(fileURLWithPath: "/tmp/ehpanda-reader-page")
        let remoteURL = URL(string: "https://example.com/page.jpg")!
        var state = ReadingReducer.State()
        state.previewURLs = [1: remoteURL]
        state.thumbnailURLs = [1: remoteURL]
        state.imageURLs = [1: remoteURL, 2: localURL]
        state.networkImageURLs = [1: remoteURL]
        state.originalImageURLs = [1: remoteURL]
        state.imageURLLoadingStates = [1: .loading]
        state.previewLoadingStates = [1: .loading]
        state.webImageLoadSuccessIndices = [1]
        state.prefetchLimitsByIndex = [1: 10]
        state.mpvKey = "key"
        state.mpvImageKeys = [1: "image-key"]
        state.mpvSkipServerIdentifiers = [1: "server"]
        let oldRefreshID = state.forceRefreshID

        state.resetRemoteImageLoadingState()

        XCTAssertEqual(state.imageURLs, [2: localURL])
        XCTAssertTrue(state.previewURLs.isEmpty)
        XCTAssertTrue(state.thumbnailURLs.isEmpty)
        XCTAssertTrue(state.networkImageURLs.isEmpty)
        XCTAssertTrue(state.originalImageURLs.isEmpty)
        XCTAssertTrue(state.imageURLLoadingStates.isEmpty)
        XCTAssertTrue(state.previewLoadingStates.isEmpty)
        XCTAssertTrue(state.webImageLoadSuccessIndices.isEmpty)
        XCTAssertTrue(state.prefetchLimitsByIndex.isEmpty)
        XCTAssertNil(state.mpvKey)
        XCTAssertTrue(state.mpvImageKeys.isEmpty)
        XCTAssertTrue(state.mpvSkipServerIdentifiers.isEmpty)
        XCTAssertNotEqual(state.forceRefreshID, oldRefreshID)
    }
}

final class ListDisplayModeTests: XCTestCase {
    func testPersistedThumbnailModeDecodesAsWaterfall() throws {
        let mode = try JSONDecoder().decode(
            ListDisplayMode.self,
            from: Data("1".utf8)
        )

        XCTAssertEqual(mode, .waterfall)
    }
}

final class AppIconTypeTests: XCTestCase {
    func testExistingPersistedRawValuesRemainStable() {
        XCTAssertEqual(AppIconType.default.rawValue, 0)
        XCTAssertEqual(AppIconType.ukiyoe.rawValue, 1)
        XCTAssertEqual(AppIconType.developer.rawValue, 2)
        XCTAssertEqual(AppIconType.standWithUkraine2022.rawValue, 3)
        XCTAssertEqual(AppIconType.notMyPresident.rawValue, 4)
        XCTAssertEqual(AppIconType.classic.rawValue, 5)
    }

    func testPrimaryAndClassicIconMappings() {
        XCTAssertNil(AppIconType.default.alternateIconName)
        XCTAssertEqual(
            AppIconType.classic.alternateIconName,
            "AppIcon_Default"
        )
        XCTAssertEqual(AppIconType(alternateIconName: nil), .default)
        XCTAssertEqual(
            AppIconType(alternateIconName: "AppIcon_Default"),
            .classic
        )
    }
}

final class LoginNavigationTests: XCTestCase {
    func testLoginNavigationStartsAtWebLoginFromSettingsRoot() {
        var state = AppReducer.State()

        state.prepareLoginNavigation(isLoggedIn: false)

        XCTAssertEqual(state.settingState.route, .account)
        guard case .some(.login) = state.settingState.accountSettingState.route else {
            return XCTFail("Expected the web login destination")
        }
    }

    func testLoginNavigationReplacesAnExistingSettingsDestination() {
        var state = AppReducer.State()
        state.settingState.route = .appearance
        state.settingState.accountSettingState.route = .ehSetting()

        state.prepareLoginNavigation(isLoggedIn: false)

        XCTAssertEqual(state.settingState.route, .account)
        guard case .some(.login) = state.settingState.accountSettingState.route else {
            return XCTFail("Expected the web login destination")
        }
    }
}

final class GalleryLocalSearchMatcherTests: XCTestCase {
    func testMatchesCompletedTagSuggestionsAgainstCachedGalleryTags() {
        var gallery = Gallery.preview
        gallery.tags = [
            GalleryTag(
                rawNamespace: TagNamespace.language.rawValue,
                contents: [
                    .init(
                        rawNamespace: TagNamespace.language.rawValue,
                        text: "chinese",
                        isVotedUp: false,
                        isVotedDown: false,
                        textColor: nil,
                        backgroundColor: nil
                    )
                ]
            )
        ]

        XCTAssertTrue(
            GalleryLocalSearchMatcher.matches(
                gallery: gallery,
                query: "l:chinese$",
                additionalText: []
            )
        )
        XCTAssertFalse(
            GalleryLocalSearchMatcher.matches(
                gallery: gallery,
                query: "l:english$",
                additionalText: []
            )
        )
    }

    func testCombinesTagAndMetadataTokens() {
        var gallery = Gallery.preview
        gallery.tags = [
            GalleryTag(
                rawNamespace: TagNamespace.language.rawValue,
                contents: [
                    .init(
                        rawNamespace: TagNamespace.language.rawValue,
                        text: "chinese",
                        isVotedUp: false,
                        isVotedDown: false,
                        textColor: nil,
                        backgroundColor: nil
                    )
                ]
            )
        ]

        XCTAssertTrue(
            GalleryLocalSearchMatcher.matches(
                gallery: gallery,
                query: "l:chinese$ panda",
                additionalText: ["Panda collection"]
            )
        )
        XCTAssertFalse(
            GalleryLocalSearchMatcher.matches(
                gallery: gallery,
                query: "l:chinese$ missing",
                additionalText: ["Panda collection"]
            )
        )
    }
}

final class GalleryCacheActivityUnitProgressTests: XCTestCase {
    func testResolvedURLsDoNotAdvanceDownloadProgress() {
        let progress = GalleryCacheActivityUnitProgress(
            cachedPageCount: 0,
            totalPageCount: 100
        )

        XCTAssertEqual(progress.completedUnitCount, 0)
        XCTAssertEqual(progress.totalUnitCount, 100)
    }

    func testProgressTracksDownloadedPagesAndClampsToTotal() {
        let partialProgress = GalleryCacheActivityUnitProgress(
            cachedPageCount: 42,
            totalPageCount: 100
        )
        let completedProgress = GalleryCacheActivityUnitProgress(
            cachedPageCount: 101,
            totalPageCount: 100
        )

        XCTAssertEqual(partialProgress.completedUnitCount, 42)
        XCTAssertEqual(completedProgress.completedUnitCount, 100)
    }
}

final class FavoritesSearchTests: XCTestCase {
    private func gallery(_ id: String = "favorites-search-test") -> Gallery {
        Gallery(
            gid: id, token: "test", title: "Chinese gallery", rating: 4, tags: [],
            category: .manga, pageCount: 1, postedDate: Date(timeIntervalSince1970: 0),
            coverURL: nil, galleryURL: nil
        )
    }

    @MainActor
    func testEmptySearchResponseReplacesExistingResults() async {
        var state = FavoritesReducer.State()
        state.keyword = "language:japanese"
        state.submittedKeyword = state.keyword
        state.rawGalleries[-1] = [gallery()]
        let revision = state.beginSearch(keyword: nil, sortOrder: nil)
        let store = TestStore(initialState: state) { FavoritesReducer() }
        await store.send(.fetchGalleriesDone(-1, revision, .success((PageNumber(), nil, [])))) {
            $0.activeRequests[-1] = nil
            $0.rawGalleries[-1] = []
            $0.rawPageNumber[-1] = PageNumber()
            $0.rawLoadingState[-1] = .failed(.notFound)
        }
    }

    @MainActor
    func testRefreshKeepsPaginationOnFailureAndRestartsItOnSuccess() {
        let first = PageNumber(lastItemTimestamp: "100", nextGalleryID: "20", isNextButtonEnabled: true)
        let next = PageNumber(lastItemTimestamp: "90", nextGalleryID: "40", isNextButtonEnabled: true)
        var state = FavoritesReducer.State()
        state.replaceGalleries(index: -1, page: first, galleries: [gallery()])
        XCTAssertTrue(state.advance(index: -1, page: next, galleries: []))
        let reducer = FavoritesReducer()
        let revision = state.beginSearch(keyword: nil, sortOrder: nil)
        XCTAssertEqual(state.pageNumber, next)
        XCTAssertNil(state.paginationRequest(index: -1))
        _ = reducer._reduce(into: &state, action: .fetchGalleriesDone(-1, revision, .failure(.networkingFailed)))
        XCTAssertEqual(state.loadingState, .idle)
        XCTAssertEqual(state.paginationRequest(index: -1)?.lastID, "40")

        let retry = state.beginSearch(keyword: nil, sortOrder: nil)
        _ = reducer._reduce(into: &state, action: .fetchGalleriesDone(-1, retry, .success((next, nil, [gallery()]))))
        XCTAssertTrue(state.advance(index: -1, page: first, galleries: []))
    }

    func testNewSearchInvalidatesEveryCachedCategoryAndPendingRequest() {
        var state = FavoritesReducer.State()
        state.rawGalleries = [-1: [gallery()], 0: [gallery()], 2: [gallery()]]
        state.rawPageNumber[0] = PageNumber(isNextButtonEnabled: true)
        state.rawFooterLoadingState[0] = .loading
        let oldRevision = state.beginRequest(index: 0)
        let revision = state.beginSearch(keyword: "  language:japanese  ", sortOrder: nil)
        XCTAssertEqual(state.keyword, "language:japanese")
        XCTAssertEqual(state.submittedKeyword, "language:japanese")
        XCTAssertTrue(state.rawGalleries.isEmpty)
        XCTAssertNil(state.rawPageNumber[0])
        XCTAssertNil(state.rawFooterLoadingState[0])
        XCTAssertEqual(state.activeRequests, [-1: revision])
        XCTAssertGreaterThan(revision, oldRevision)
    }

    @MainActor
    func testOldSearchAndPaginationResponsesCannotRestorePreviousResults() async {
        var state = FavoritesReducer.State()
        let oldRevision = state.beginSearch(keyword: "language:chinese", sortOrder: nil)
        _ = state.beginSearch(keyword: "language:japanese", sortOrder: nil)
        let store = TestStore(initialState: state) { FavoritesReducer() }
        await store.send(.fetchGalleriesDone(-1, oldRevision, .success((PageNumber(), nil, [gallery()]))))
        await store.send(.fetchMoreGalleriesDone(-1, oldRevision, .success((PageNumber(), nil, [gallery()]))))
        await store.send(.fetchGalleriesDone(-1, oldRevision, .failure(.parseFailed)))
    }

    func testReplacementRequestHasNewIdentityEvenWithTheSameQuery() {
        var state = FavoritesReducer.State()
        let first = state.beginSearch(keyword: "l:japanese", sortOrder: nil)
        let second = state.beginSearch(keyword: "l:japanese", sortOrder: nil)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(state.activeRequests[-1], second)
    }

    func testClearingSearchInvalidatesFilteredCategories() {
        var state = FavoritesReducer.State()
        _ = state.beginSearch(keyword: "l:chinese", sortOrder: nil)
        state.rawGalleries[1] = [gallery()]
        _ = state.beginSearch(keyword: "", sortOrder: nil)
        XCTAssertTrue(state.rawGalleries.isEmpty)
        XCTAssertEqual(state.submittedKeyword, "")
    }

    func testSortChangeInvalidatesCachedCategories() {
        var state = FavoritesReducer.State()
        state.sortOrder = .favoritedTime
        state.rawGalleries[0] = [gallery()]
        _ = state.beginSearch(keyword: nil, sortOrder: .lastUpdateTime)
        XCTAssertTrue(state.rawGalleries.isEmpty)
        XCTAssertEqual(state.sortOrder, .lastUpdateTime)
    }

    func testPaginationUsesSubmittedQueryAndServerCursorNotTheDraftOrOldGallery() throws {
        var state = FavoritesReducer.State()
        state.submittedKeyword = "language:chinese"
        state.keyword = "language:japanese"
        state.rawGalleries[2] = [gallery("old-gallery")]
        state.rawPageNumber[2] = PageNumber(
            lastItemTimestamp: "1234", nextGalleryID: "5678", isNextButtonEnabled: true
        )
        let request = try XCTUnwrap(state.paginationRequest(index: 2))
        XCTAssertEqual(request.favIndex, 2)
        XCTAssertEqual(request.keyword, "language:chinese")
        XCTAssertEqual(request.lastID, "5678")
        XCTAssertEqual(request.lastTimestamp, "1234")
        state.rawLoadingState[2] = .loading
        XCTAssertNil(state.paginationRequest(index: 2))
    }

    func testEmptyFilteredPageRetainsServerPaginationCursor() throws {
        let document = try Kanna.HTML(html: """
        <html><body><div class="searchnav">
        <a href="https://example.com/favorites.php?next=5678-1234">Next &gt;</a>
        </div></body></html>
        """, encoding: .utf8)
        let page = Parser.parsePageNum(doc: document)
        XCTAssertTrue(try Parser.parseGalleries(doc: document).isEmpty)
        XCTAssertEqual(page.nextGalleryID, "5678")
        XCTAssertEqual(page.lastItemTimestamp, "1234")
        var state = FavoritesReducer.State()
        state.rawGalleries[-1] = []
        state.rawPageNumber[-1] = page
        XCTAssertNotNil(state.paginationRequest(index: -1))
    }

    func testFavoritesURLsPreserveLanguageSearchOnFirstAndFollowingPages() throws {
        let keyword = "l:japanese$"
        let urls = [
            URLUtil.favoritesList(favIndex: 2, keyword: keyword),
            URLUtil.moreFavoritesList(favIndex: 2, lastID: "5678", lastTimestamp: "1234", keyword: keyword)
        ]
        for url in urls {
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(items.first { $0.name == "f_search" }?.value, keyword)
            XCTAssertEqual(items.first { $0.name == "favcat" }?.value, "2")
            XCTAssertEqual(items.first { $0.name == "st" }?.value, "on")
        }
        XCTAssertEqual(TagNamespace.language.abbreviation, "l")
    }
}

final class NavigationLayoutSettingTests: XCTestCase {
    @Observable
    final class EditorDraft {
        var setting = Setting()
    }

    @MainActor
    func testPhoneSearchTabRespectsCustomOrder() async throws {
        guard !DeviceUtil.isPad else { throw XCTSkip("Phone-specific tab ordering") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var state = AppReducer.State()
        state.settingState.setting.tabBarItems = [.home, .search, .popular, .favorites]
        state.tabBarState.tabBarItemType = .more
        let store = Store(initialState: state) {
            Reduce<AppReducer.State, AppReducer.Action> { state, action in
                if case let .setNavigationItems(tabs) = action {
                    state.settingState.setting.tabBarItems = tabs
                }
                return .none
            }
        }
        let host = UIHostingController(rootView: TabBarView(store: store))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(600))
        let controller = try XCTUnwrap(findTabController(in: host))
        XCTAssertFalse(controller.tabs.contains { $0 is UISearchTab })
        XCTAssertEqual(
            controller.tabBar.items?.map(\.title),
            [AppNavigationItem.home, .search, .popular, .favorites, .more].map(\.title)
        )

        store.send(.setNavigationItems([.popular, .search, .favorites]))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(
            controller.tabBar.items?.map(\.title),
            [AppNavigationItem.popular, .search, .favorites, .more].map(\.title)
        )
    }

    @MainActor
    private func findTabController(in controller: UIViewController) -> UITabBarController? {
        if let tabController = controller as? UITabBarController { return tabController }
        return controller.children.lazy.compactMap { self.findTabController(in: $0) }.first
    }

    func testDefaultLayoutHasFourShortcutsAndAll() {
        XCTAssertEqual(Setting().phoneTabItems, [.home, .search, .favorites, .cache, .more])
        XCTAssertEqual(Setting().availableTabItems, [.popular, .watched, .history])
    }

    func testLegacyDefaultsAdoptNewDefaults() throws {
        for json in ["{}", #"{"tabBarItems":["search"]}"#] {
            let setting = try JSONDecoder().decode(Setting.self, from: Data(json.utf8))
            XCTAssertEqual(setting.tabBarItems, AppNavigationItem.defaultTabItems)
        }
    }

    func testLegacyCustomOrderPreservesImplicitHomeAndAllChoices() throws {
        let json = #"{"tabBarItems":["popular","search","history"],"moreItems":["cache","favorites","watched"]}"#
        let setting = try JSONDecoder().decode(Setting.self, from: Data(json.utf8))
        XCTAssertEqual(setting.tabBarItems, [.home, .popular, .search, .history])
        XCTAssertEqual(setting.availableTabItems, [.watched, .favorites, .cache])
    }

    func testLegacyEmptyLayoutRetainsOnlyHome() throws {
        let setting = try JSONDecoder().decode(Setting.self, from: Data(#"{"tabBarItems":[]}"#.utf8))
        XCTAssertEqual(setting.phoneTabItems, [.home, .more])
    }

    func testCurrentLayoutsRoundTripWithoutAddingHomeOrResettingSearch() throws {
        for items: [AppNavigationItem] in [[], [.search], [.cache, .search, .history]] {
            var setting = Setting()
            setting.tabBarItems = items
            let decoded = try JSONDecoder().decode(Setting.self, from: JSONEncoder().encode(setting))
            XCTAssertEqual(decoded.tabBarItems, items)
        }
    }

    func testFullBarRequiresExplicitReplacement() {
        var setting = Setting()
        XCTAssertFalse(setting.addNavigationItem(.popular))
        XCTAssertEqual(setting.tabBarItems, AppNavigationItem.defaultTabItems)
        XCTAssertTrue(setting.addNavigationItem(.popular, replacing: .search))
        XCTAssertEqual(setting.tabBarItems, [.home, .popular, .favorites, .cache])
    }

    func testInvalidReplacementAndDuplicateLeaveLayoutUnchanged() {
        var setting = Setting()
        XCTAssertFalse(setting.addNavigationItem(.cache, replacing: .home))
        XCTAssertFalse(setting.addNavigationItem(.popular, replacing: .history))
        XCTAssertFalse(setting.addNavigationItem(.more, replacing: .home))
        XCTAssertFalse(setting.addNavigationItem(.setting, replacing: .home))
        XCTAssertEqual(setting.tabBarItems, AppNavigationItem.defaultTabItems)
    }

    func testHomeAndSearchAreOrdinaryRemovableAndReorderableItems() {
        var setting = Setting()
        setting.tabBarItems = []
        XCTAssertTrue(setting.addNavigationItem(.search))
        XCTAssertTrue(setting.addNavigationItem(.home))
        setting.tabBarItems.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertEqual(setting.phoneTabItems, [.home, .search, .more])
        setting.tabBarItems.remove(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(setting.phoneTabItems, [.search, .more])
    }

    func testNormalizationRepairsDuplicatesInvalidItemsAndOverflow() {
        var setting = Setting()
        setting.tabBarItems = [.home, .setting, .search, .search, .popular, .watched, .history, .more]
        setting.normalizeNavigationItems()
        XCTAssertEqual(setting.tabBarItems, [.home, .search, .popular, .watched])
        XCTAssertEqual(setting.availableTabItems, [.history, .favorites, .cache])
    }

    @MainActor
    func testAllCatalogDestinationsRemainReachableWithEveryPinConfiguration() {
        for pins: [AppNavigationItem] in [[], [.search], AppNavigationItem.defaultTabItems] {
            var state = AppReducer.State()
            state.settingState.setting.tabBarItems = pins
            for item in AppNavigationItem.allCases {
                state.navigateToSection(item)
                if pins.contains(item) || item == .more {
                    XCTAssertEqual(state.tabBarState.tabBarItemType, item)
                    XCTAssertNil(state.moreState.route)
                } else {
                    XCTAssertEqual(state.tabBarState.tabBarItemType, .more)
                    XCTAssertEqual(state.moreState.route, item)
                }
            }
        }
    }

    @MainActor
    func testRemovingSelectedTabPreservesItsDestinationInAll() {
        var state = AppReducer.State()
        state.settingState.setting.tabBarItems = [.search]
        state.reconcileNavigationSelection(usesNativeTabs: false)
        XCTAssertEqual(state.tabBarState.tabBarItemType, .more)
        XCTAssertEqual(state.moreState.route, .home)
        state.navigateToSection(.search)
        state.reconcileNavigationSelection(usesNativeTabs: false)
        XCTAssertEqual(state.tabBarState.tabBarItemType, .search)
        XCTAssertNil(state.moreState.route)
    }

    @MainActor
    func testPhoneCustomizationDoesNotAffectIPadSelectionOrDefaults() {
        var state = AppReducer.State()
        state.settingState.setting.tabBarItems = []
        state.navigateToSection(.setting, usesNativeTabs: true)
        state.reconcileNavigationSelection(usesNativeTabs: true)
        XCTAssertEqual(state.tabBarState.tabBarItemType, .setting)
        XCTAssertNil(state.moreState.route)
        XCTAssertEqual(AppNavigationItem.home.defaultTabBarVisibility, .visible)
        XCTAssertEqual(AppNavigationItem.search.defaultTabBarVisibility, .visible)
        XCTAssertEqual(AppNavigationItem.cache.defaultTabBarVisibility, .visible)
        XCTAssertEqual(AppNavigationItem.setting.defaultTabBarVisibility, .hidden)
    }

    @MainActor
    func testStartupUsesFirstPinnedTabWithoutOverwritingPendingNavigation() {
        var state = AppReducer.State()
        state.settingState.setting.tabBarItems = [.cache, .search]
        state.restoreInitialNavigationSelection(usesNativeTabs: false)
        XCTAssertEqual(state.tabBarState.tabBarItemType, .cache)
        state.navigateToSection(.search)
        state.restoreInitialNavigationSelection(usesNativeTabs: false)
        XCTAssertEqual(state.tabBarState.tabBarItemType, .search)
        state.navigateToSection(.home)
        state.restoreInitialNavigationSelection(usesNativeTabs: false)
        XCTAssertEqual(state.moreState.route, .home)
        state.navigateToSection(.more)
        state.settingState.setting.tabBarItems = []
        state.restoreInitialNavigationSelection(usesNativeTabs: false)
        XCTAssertEqual(state.tabBarState.tabBarItemType, .more)
        XCTAssertNil(state.moreState.route)
    }

    func testPreviouslyHiddenIPadSidebarItemsBecomeReachableAgain() {
        var customization = TabViewCustomization()
        for item in AppNavigationItem.iPadItems {
            customization[tab: item.customizationID].sidebarVisibility = .hidden
        }
        let normalized = customization.preservingFullNavigationSidebar()
        for item in AppNavigationItem.iPadItems {
            XCTAssertEqual(normalized[tab: item.customizationID].sidebarVisibility, .visible)
        }
    }

    @MainActor
    func testUnpinnedHomeReusesAllNavigationStack() async throws {
        guard !DeviceUtil.isPad else { throw XCTSkip("Phone All catalog") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var state = AppReducer.State()
        state.settingState.setting.tabBarItems = [.search]
        state.tabBarState.tabBarItemType = .more
        let store = Store(initialState: state) {
            Reduce<AppReducer.State, AppReducer.Action> { state, action in
                if case let .navigateToSection(item) = action { state.navigateToSection(item) }
                if case let .home(.setNavigation(route)) = action { state.homeState.route = route }
                return .none
            }
        }
        let host = UIHostingController(rootView: TabBarView(store: store))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(500))
        store.send(.navigateToSection(.home))
        try await Task.sleep(for: .milliseconds(600))
        let tabs = try XCTUnwrap(findTabController(in: host))
        let selected = try XCTUnwrap(tabs.selectedViewController)
        func navigationControllers(in controller: UIViewController) -> [UINavigationController] {
            (controller as? UINavigationController).map { [$0] } ?? controller.children.flatMap {
                navigationControllers(in: $0)
            }
        }
        let navigation = try XCTUnwrap(navigationControllers(in: selected).first)
        XCTAssertEqual(navigation.viewControllers.count, 2)
        XCTAssertTrue(navigationControllers(in: try XCTUnwrap(navigation.topViewController)).isEmpty)
        store.send(.home(.setNavigation(.section(.frontpage))))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(navigation.viewControllers.count, 3)
    }

    @MainActor
    func testEditorUpdatesEditingControlsWithoutReopening() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let draft = EditorDraft()
        draft.setting.tabBarItems = [.home, .search, .favorites]
        let host = UIHostingController(rootView: NavigationStack {
            NavigationItemsEditorList(
                draft: Binding(get: { draft.setting }, set: { draft.setting = $0 }),
                pendingItem: .constant(nil)
            )
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        func descendants(of view: UIView) -> [UIView] {
            [view] + view.subviews.flatMap { descendants(of: $0) }
        }
        @discardableResult
        func checkControls(_ name: String, capture: Bool = false) async throws -> UICollectionView {
            try await Task.sleep(for: .milliseconds(300))
            let list = try XCTUnwrap(descendants(of: host.view).compactMap { $0 as? UICollectionView }.first)
            XCTAssertEqual(list.numberOfItems(inSection: 0), draft.setting.tabBarItems.count, name)
            XCTAssertEqual(list.numberOfItems(inSection: 2), draft.setting.availableTabItems.count, name)
            for section in 0..<list.numberOfSections {
                for item in 0..<list.numberOfItems(inSection: section) {
                    let indexPath = IndexPath(item: item, section: section)
                    list.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
                    list.layoutIfNeeded()
                    let cell = try XCTUnwrap(list.cellForItem(at: indexPath) as? UICollectionViewListCell)
                    XCTAssertEqual(cell.accessories.count, section == 0 ? 2 : 0, "\(name): \(indexPath)")
                    if section == 0 {
                        XCTAssertTrue(cell.configurationState.isEditing,
                                      "\(name): pinned item \(item) must enter edit mode immediately")
                    }
                }
            }
            if capture {
                list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
                let screenshot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                })
                screenshot.name = name
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
            return list
        }
        try await checkControls("Before adding")
        XCTAssertTrue(draft.setting.addNavigationItem(.popular))
        try await checkControls("After adding", capture: true)
        XCTAssertTrue(draft.setting.addNavigationItem(.history, replacing: .search))
        try await checkControls("After replacement")
        draft.setting.tabBarItems.remove(at: 3)
        try await checkControls("After removal")
        XCTAssertTrue(draft.setting.addNavigationItem(.popular))
        let listBeforeReordering = try await checkControls("After re-adding")
        draft.setting.tabBarItems.move(fromOffsets: IndexSet(integer: 3), toOffset: 0)
        let listAfterReordering = try await checkControls("After reordering")
        XCTAssertTrue(listBeforeReordering === listAfterReordering, "Reordering must not rebuild the list")
        draft.setting.tabBarItems = []
        try await checkControls("After removing all")
        XCTAssertTrue(draft.setting.addNavigationItem(.cache))
        try await checkControls("After first addition to empty list")
        draft.setting.tabBarItems = AppNavigationItem.defaultTabItems
        try await checkControls("After restoring defaults", capture: true)
    }

    @MainActor
    func testEditorRendersAtCompactWidthAndAccessibilityTextSize() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: NavigationItemsEditor(
            tabBarItems: AppNavigationItem.defaultTabItems,
            onSave: { _ in XCTFail("Rendering must not save changes") }
        ).environment(\.dynamicTypeSize, .xxxLarge))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(500))
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
        attachment.name = "Navigation editor large text"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testIPadNativeTabPlacementAndSidebarCatalog() async throws {
        guard DeviceUtil.isPad else { throw XCTSkip("iPad native customization") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        var state = AppReducer.State()
        state.settingState.setting.tabBarItems = []
        state.tabBarState.tabBarItemType = .search
        let store = Store(initialState: state) {
            Reduce<AppReducer.State, AppReducer.Action> { _, _ in .none }
        }
        let host = UIHostingController(rootView: TabBarView(store: store))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(600))
        let controller = try XCTUnwrap(findTabController(in: host))
        let initialScreenshot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
        initialScreenshot.name = "iPad initial tabs"
        initialScreenshot.lifetime = .keepAlways
        add(initialScreenshot)
        // SwiftUI 26 uses legacy viewControllers; SwiftUI 27 exposes UITab objects.
        if controller.tabs.isEmpty {
            XCTAssertEqual(
                Set(controller.viewControllers?.compactMap { $0.tabBarItem.title } ?? []),
                Set(AppNavigationItem.iPadItems.map(\.title))
            )
        } else {
            XCTAssertEqual(Set(controller.tabs.map(\.title)), Set(AppNavigationItem.iPadItems.map(\.title)))
            XCTAssertFalse(controller.tabs.contains { $0 is UISearchTab })
            for item in AppNavigationItem.iPadItems {
                let tab = try XCTUnwrap(controller.tabs.first { $0.title == item.title })
                XCTAssertFalse(tab.isHidden, "\(item) must remain in the sidebar")
                XCTAssertFalse(tab.allowsHiding)
                if item == .setting {
                    XCTAssertEqual(tab.preferredPlacement, .sidebarOnly)
                } else {
                    XCTAssertTrue(
                        [UITab.Placement.automatic, .default, .optional].contains(tab.preferredPlacement),
                        "\(item) has unexpected placement \(tab.preferredPlacement.rawValue)"
                    )
                }
            }
        }
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
        attachment.name = "iPad native tabs"
        attachment.lifetime = .keepAlways
        add(attachment)

        host.traitOverrides.horizontalSizeClass = .compact
        try await Task.sleep(for: .milliseconds(600))
        let compactController = try XCTUnwrap(findTabController(in: host))
        let compactScreenshot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        })
        compactScreenshot.name = "iPad compact tabs"
        compactScreenshot.lifetime = .keepAlways
        add(compactScreenshot)
        XCTAssertFalse(compactController.tabBar.items?.isEmpty ?? true)
        XCTAssertEqual(compactController.tabBar.items?.last?.title, compactController.moreNavigationController.tabBarItem.title)
        let compactTitles = compactController.tabs.isEmpty
            ? compactController.viewControllers?.compactMap { $0.tabBarItem.title } ?? []
            : compactController.tabs.map(\.title)
        XCTAssertEqual(Set(compactTitles), Set(AppNavigationItem.iPadItems.map(\.title)))
        XCTAssertTrue(compactTitles.contains(AppNavigationItem.setting.title),
                      "Settings must remain reachable through native overflow in compact windows")
    }
}

private final class GalleryDownloadProtocol: URLProtocol {
    private static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!
    private static let lock = NSLock()
    private static var slowPage: GalleryDownloadProtocol?
    private static var paths = [String]()

    static func reset() {
        lock.withLock {
            slowPage = nil
            paths = []
        }
    }

    static var requests: [String] { lock.withLock { paths } }
    static var hasSlowPage: Bool { lock.withLock { slowPage != nil } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let path = url.path
        let count = Self.lock.withLock {
            Self.paths.append(path)
            return Self.paths.filter { $0 == path }.count
        }
        switch path {
        case "/gallery", "/shrink", "/truncated", "/bad-jump", "/empty-jump", "/malformed", "/limited":
            let number = Int(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "p" }?.value ?? "0")!
            if path == "/limited", number == 1 { return send(Data("limited".utf8), status: 429) }
            if (path == "/bad-jump" && number == 6) || (path == "/malformed" && number == 1) {
                return html("<div>No gallery</div>")
            }
            if path == "/empty-jump", number == 6 { return html("<div id='gdt'></div>") }
            let width: Int
            switch path {
            case "/shrink" where number > 0: width = 20
            case "/bad-jump", "/empty-jump": width = number == 0 ? 40 : 60
            default: width = 40
            }
            let visible = path == "/truncated" && number == 0 ? 1 : width
            let links = (1...visible).map { offset in
                let index = number * width + offset
                return """
                <a href="https://gallery.invalid/view/\(index)"><div title="Page \(index): test" style="x"></div></a>
                """
            }
            html("<div id='gdt'>\(links.joined())</div>")
        case "/multi":
            html("<div id='gdt'><a href='https://gallery.invalid/mpv/1'><div title='Page 1: a' style='x'></div></a></div>")
        case "/mpv/1":
            html("""
            <script type="text/javascript">var mpvkey = "key";
            var imagelist = [{"k":"a"},{"k":"b"}];</script>
            """)
        case "/image/200":
            // Release this page only when a different worker reaches the end.
            Self.lock.withLock { Self.slowPage = self }
        case "/image/201" where count == 1, _ where path.hasPrefix("/transient/") && count == 1:
            send(Data("expired".utf8), status: 403)
        case "/view/202" where url.query != "nl=dead":
            html("""
            <div id='i3'><img src='https://gallery.invalid/unavailable'></div>
            <div id='i6'><a id='loadfail' onclick="return nl('dead')">Retry</a></div>
            """)
        case "/unavailable":
            send(Data("expired".utf8), status: 503)
        case "/blocked":
            send(Data("limited".utf8), status: 429)
        case "/invalid":
            html("<div id='gdt'><a href='https://gallery.invalid/invalid-view'><div title='Page 2: b' style='x'></div></a></div>")
        case "/invalid-view":
            html("<div id='i3'><img src='https://gallery.invalid/broken'></div>")
        case "/broken":
            send(Data("not an image".utf8))
        case "/missing-original", "/expired":
            send(Data("missing".utf8), status: 404)
        default:
            if path.hasPrefix("/view/") {
                html("<div id='i3'><img src='https://gallery.invalid/image/\(url.lastPathComponent)'></div>")
            } else if request.httpMethod == "POST" {
                send(Data(#"{"i":"https://gallery.invalid/image/2"}"#.utf8), mime: "application/json")
            } else {
                send(Self.png)
            }
        }
    }

    static func releaseSlowPage() {
        let page = lock.withLock {
            defer { slowPage = nil }
            return slowPage
        }
        page?.send(png)
    }

    override func stopLoading() {
        Self.lock.withLock {
            if Self.slowPage === self { Self.slowPage = nil }
        }
    }

    private func html(_ text: String) {
        send(Data(text.utf8), mime: "text/html")
    }

    private func send(_ data: Data, status: Int = 200, mime: String = "image/png") {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": mime, "Content-Length": String(data.count)]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class SceneRegressionTests: XCTestCase {
    func testFailedAuthorizationCannotBeBypassedByBriefInactivity() async {
        var initial = AppLockReducer.State()
        initial.becameInactiveDate = .distantPast
        let store = TestStore(initialState: initial) { AppLockReducer() } withDependencies: {
            $0.authorizationClient = .noop
        }
        await store.send(.onBecomeActive(60, 10)) {
            $0.isAppLocked = true
            $0.blurRadius = 10
        }
        await store.receive(.authorize) { $0.isAuthorizing = true }
        await store.receive(.authorizeDone(false)) { $0.isAuthorizing = false }
        await store.send(.onBecomeInactive(10))
        await store.send(.onBecomeActive(60, 10))
        XCTAssertTrue(store.state.isAppLocked)
        store.dependencies.authorizationClient = .init(passcodeNotSet: { false }, localAuthroize: { _ in true })
        await store.send(.authorize) { $0.isAuthorizing = true }
        await store.receive(.authorizeDone(true)) { $0.isAuthorizing = false }
        await store.receive(.unlockApp) {
            $0.isAppLocked = false
            $0.becameInactiveDate = nil
            $0.setBlurRadius(0)
        }
    }

    func testReaderChangesPreserveNewerPrivacyAndNavigationPreferences() async {
        var old = Setting()
        old.enablesVisualSearch = true
        old.enablesSystemContentSearch = true
        var main = old
        main.enablesSystemContentSearch = false
        main.enablesVisualSearch = false
        main.autoLockPolicy = .instantly
        main.tabBarItems = [.search, .home]
        main.prefetchLimit = 25
        var reader = old
        reader.readingDirection = .rightToLeft
        reader.enablesDualPageMode = true
        let change = SettingChange(before: old, after: reader)
        XCTAssertFalse(change.affectsSystemSearch)
        XCTAssertTrue(SettingChange(before: old, after: main).affectsSystemSearch)
        var expected = main
        expected.readingDirection = .rightToLeft
        expected.enablesDualPageMode = true
        XCTAssertEqual(change.applying(to: main), expected)
        var initial = AppReducer.State()
        initial.settingState.hasLoadedInitialSetting = true
        initial.settingState.setting = main
        let store = TestStore(initialState: initial) { AppReducer() }
        await store.send(.settingChanged(change)) { $0.settingState.setting = expected }
        await store.send(.settingChanged(change))
    }
}

final class GalleryCacheLibraryIndexTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
    }

    func testLibraryIndexRoundTripsCacheItems() throws {
        let fingerprint = GalleryCacheDirectoryFingerprint(
            creationDate: Date(timeIntervalSince1970: 100.123_456),
            modificationDate: Date(timeIntervalSince1970: 200.654_321),
            manifest: .init(
                modificationDate: Date(timeIntervalSince1970: 300.456_789),
                byteCount: 512
            ),
            jHenTaiMetadata: nil
        )
        let entry = GalleryCacheLibraryIndex.DirectoryEntry(
            fingerprint: fingerprint,
            item: makeCacheItem()
        )
        let index = GalleryCacheLibraryIndex(
            directories: [entry.item.folderName: entry]
        )
        let store = GalleryCacheLibraryIndexStore(
            fileURL: temporaryDirectoryURL.appendingPathComponent("index.json"),
            maximumByteCount: 1_000_000
        )

        try store.save(index)

        XCTAssertEqual(store.load(), index)
    }

    func testLibraryIndexRejectsCorruptData() throws {
        let fileURL = temporaryDirectoryURL.appendingPathComponent("index.json")
        try Data("not-json".utf8).write(to: fileURL)
        let store = GalleryCacheLibraryIndexStore(
            fileURL: fileURL,
            maximumByteCount: 1_000_000
        )

        XCTAssertNil(store.load())
    }

    func testDirectoryFingerprintChangesAfterManualPageAddition() throws {
        let directoryURL = temporaryDirectoryURL.appendingPathComponent(
            "123456 - Gallery",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: false
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000)],
            ofItemAtPath: directoryURL.path
        )
        let before = try XCTUnwrap(
            GalleryCacheDirectoryFingerprint.capture(at: directoryURL)
        )

        try Data([0x01]).write(to: directoryURL.appendingPathComponent("001.jpg"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 2_000)],
            ofItemAtPath: directoryURL.path
        )
        let after = try XCTUnwrap(
            GalleryCacheDirectoryFingerprint.capture(at: directoryURL)
        )

        XCTAssertNotEqual(after, before)
    }

    func testDirectoryFingerprintTracksManifestReplacement() throws {
        let directoryURL = temporaryDirectoryURL.appendingPathComponent(
            "123456 - Gallery",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: false
        )
        let manifestURL = directoryURL.appendingPathComponent(
            GalleryCacheItem.manifestFileName
        )
        try Data([0x01]).write(to: manifestURL)
        let before = try XCTUnwrap(
            GalleryCacheDirectoryFingerprint.capture(at: directoryURL)
        )

        try Data([0x01, 0x02]).write(to: manifestURL, options: .atomic)
        let after = try XCTUnwrap(
            GalleryCacheDirectoryFingerprint.capture(at: directoryURL)
        )

        XCTAssertNotEqual(after.manifest, before.manifest)
    }

    func testRefreshReconcilesManuallyAddedAndDeletedPages() async throws {
        let rootURL = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let gid = String(Int.random(in: 900_000_000...999_999_999))
        let folderName = "\(gid) - Integration Test \(UUID().uuidString)"
        let directoryURL = rootURL.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: false
        )
        defer { try? FileManager.default.removeItem(at: directoryURL) }

        try Data([0x01]).write(to: directoryURL.appendingPathComponent("001.jpg"))
        let item = makeCacheItem(gid: gid, folderName: folderName)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(item).write(
            to: directoryURL.appendingPathComponent(GalleryCacheItem.manifestFileName),
            options: .atomic
        )

        let firstRefresh = await CacheClient.live.refresh()
        XCTAssertTrue(firstRefresh)
        let initialItem = await CacheClient.live.item(gid)
        var refreshedItem = try XCTUnwrap(initialItem)
        XCTAssertEqual(refreshedItem.cachedPageCount, 1)
        XCTAssertEqual(refreshedItem.status, .paused)

        let other = makeCacheItem(gid: String(Int.random(in: 800_000_000...899_999_999)))
        let manager = GalleryCacheManager.shared
        let operation = await manager.enqueue(
            gallery: other.gallery, detail: other.detail, options: .init(setting: Setting())
        )
        XCTAssertNotNil(operation)
        let enqueuedItem = await manager.item(gid: other.id)
        let enqueuedDirectory = try XCTUnwrap(enqueuedItem?.directoryURL)
        try Data([0x01]).write(to: enqueuedDirectory.appendingPathComponent("001.jpg"))
        try Data([0x02]).write(to: directoryURL.appendingPathComponent("002.jpg"))
        let duringOperation = await CacheClient.live.refresh()
        let queued = await manager.item(gid: other.id)
        let addedPageItem = await CacheClient.live.item(gid)
        if let operation {
            await manager.pause(gid: other.id, expectedOperationID: operation.id)
            let reconciled = await manager.item(gid: other.id)
            XCTAssertEqual(reconciled?.pageFiles, [1: "001.jpg"])
            await manager.delete(gid: other.id)
        }
        XCTAssertTrue(duringOperation)
        XCTAssertEqual(queued?.status, .queued)
        XCTAssertEqual(queued?.cachedPageCount, 0)
        refreshedItem = try XCTUnwrap(addedPageItem)
        XCTAssertEqual(refreshedItem.cachedPageCount, 2)
        XCTAssertEqual(refreshedItem.status, .completed)

        try FileManager.default.removeItem(
            at: directoryURL.appendingPathComponent("001.jpg")
        )
        let afterDeletion = await CacheClient.live.refresh()
        XCTAssertTrue(afterDeletion)
        let deletedPageItem = await CacheClient.live.item(gid)
        refreshedItem = try XCTUnwrap(deletedPageItem)
        XCTAssertEqual(refreshedItem.pageFiles, [2: "002.jpg"])
        XCTAssertEqual(refreshedItem.status, .paused)

        try FileManager.default.removeItem(at: directoryURL)
        let afterRemoval = await CacheClient.live.refresh()
        XCTAssertTrue(afterRemoval)
        let removedItem = await CacheClient.live.item(gid)
        XCTAssertNil(removedItem)
    }

    func testDeleteLogRejectsParentDirectoryTraversal() async {
        let result = await FileClient.live.deleteLog("../unrelated.log")

        XCTAssertEqual(result, .failure(.notFound))
    }

    func testDeleteLogTreatsAnAlreadyMissingFileAsDeleted() async {
        let fileName = "missing-\(UUID().uuidString).log"

        let result = await FileClient.live.deleteLog(fileName)

        XCTAssertEqual(result, .success(fileName))
    }

    private func downloader(concurrency: Int = 3) -> GalleryPageDownloader {
        GalleryDownloadProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GalleryDownloadProtocol.self]
        config.timeoutIntervalForResource = 10
        return GalleryPageDownloader(session: URLSession(configuration: config), concurrency: concurrency)
    }

    func testTargetedRetryOnlyRequestsOneMissingPage() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 300)
        item.remoteImageURLs = [:]
        XCTAssertEqual(item.missingPages(only: 1), [])
        XCTAssertEqual(item.missingPages(only: 301), [])
        item.retryPage = 253
        let restored = try JSONDecoder().decode(GalleryCacheItem.self, from: JSONEncoder().encode(item))
        var written = [Int]()
        try await worker.downloadMissingPages(of: restored) { written.append($0.index) }
        XCTAssertEqual(written, [253])
        let images = GalleryDownloadProtocol.requests.filter { $0.hasPrefix("/image/") }
        XCTAssertEqual(images, ["/image/253"])
        XCTAssertEqual(GalleryDownloadProtocol.requests.filter { $0 == "/gallery" }.count, 2)
        item.pageFiles[253] = "253.jpg"
        XCTAssertEqual(item.missingPages(only: 253), [])
        XCTAssertEqual(item.missingPages().count, 298)
        XCTAssertFalse(item.hasAllPages)
    }

    func testRetryKeepsProgressWhenThumbnailGridShrinks() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 300, path: "shrink")
        item.retryPage = 253
        var written = [Int]()
        try await worker.downloadMissingPages(of: item) { written.append($0.index) }
        XCTAssertEqual(written, [253])
        // Initial page, estimated page 6, then advance from 7 through 12.
        XCTAssertLessThanOrEqual(GalleryDownloadProtocol.requests.filter { $0 == "/shrink" }.count, 8)
    }

    func testRetryRecoversFromTruncatedOrInvalidJump() async throws {
        for path in ["truncated", "bad-jump", "empty-jump"] {
            let worker = downloader()
            defer { worker.session.invalidateAndCancel() }
            var item = makeCacheItem(pageCount: 300, path: path)
            item.retryPage = 253
            var written = [Int]()
            do {
                try await worker.downloadMissingPages(of: item) { written.append($0.index) }
            } catch {
                XCTFail("Unexpected error for \(path): \(error)")
            }
            XCTAssertEqual(written, [253], path)
            let requests = GalleryDownloadProtocol.requests
            XCTAssertEqual(requests.filter { $0.hasPrefix("/image/") }, ["/image/253"], path)
            XCTAssertEqual(requests.filter { $0 == "/" + path }.count, path == "truncated" ? 7 : 6, path)
        }
    }

    func testBrokenDirectoryStillDownloadsResolvedPages() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 42, path: "malformed")
        for page in 3..<40 { item.pageFiles[page] = "\(page).jpg" }
        var written = [Int]()
        do {
            try await worker.downloadMissingPages(of: item) { written.append($0.index) }
            XCTFail("Expected missing directory")
        } catch {
            XCTAssertEqual((error as? GalleryPageFailures)?.reasons[41] as? AppError, .parseFailed)
            GalleryCacheManager.recordDownloadFailure(error, in: &item)
            XCTAssertEqual(Set(item.pageFailures?.keys.map { $0 } ?? []), [41, 42])
        }
        XCTAssertEqual(written, [2, 40])
        XCTAssertEqual(GalleryDownloadProtocol.requests.filter { $0 == "/malformed" }.count, 2)
    }

    func testDirectoryRejectionStopsBeforeDownloadingKnownLinks() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 42, path: "limited")
        do {
            try await worker.downloadMissingPages(of: item) { _ in XCTFail("Downloaded after rate limit") }
            XCTFail("Expected rejection")
        } catch {
            GalleryCacheManager.recordDownloadFailure(error, in: &item)
            XCTAssertEqual(item.errorDescription, "HTTP 429")
        }
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/limited", "/limited"])
    }

    func testMalformedDirectoryDoesNotDiscardLaterDirectLinks() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 41, path: "malformed")
        for index in 2...10 {
            item.remoteImageURLs[index] = URL(string: index == 10
                ? "https://gallery.invalid/ok/10" : "https://gallery.invalid/expired")
        }
        for index in 11...40 { item.pageFiles[index] = "\(index).jpg" }
        var written = [Int]()
        do {
            try await worker.downloadMissingPages(of: item) { written.append($0.index) }
            XCTFail("Expected unresolved pages")
        } catch let failures as GalleryPageFailures {
            XCTAssertEqual(Set(failures.reasons.keys), Set(2...9).union([41]))
            XCTAssertEqual(failures.reasons[41] as? AppError, .parseFailed)
        }
        XCTAssertEqual(written, [10])
        XCTAssertEqual(GalleryDownloadProtocol.requests.filter { $0 == "/expired" }.count, 8)
    }

    func testLargeGalleryPassesStalledPageAndRetriesOnlyExpiredImage() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 300)
        item.remoteImageURLs = [:]
        var written = [Int]()
        try await worker.downloadMissingPages(of: item) { page in
            written.append(page.index)
            if page.index == 300 {
                XCTAssertFalse(written.contains(200))
                GalleryDownloadProtocol.releaseSlowPage()
            }
        }
        let paths = GalleryDownloadProtocol.requests
        XCTAssertEqual(written.sorted(), Array(2...300))
        XCTAssertEqual(paths.filter { $0 == "/gallery" }.count, 8)
        XCTAssertEqual(paths.filter { $0 == "/image/201" }.count, 2)
        XCTAssertEqual(paths.filter { $0 == "/view/201" }.count, 2)
        XCTAssertEqual(paths.filter { $0 == "/view/202" }.count, 2)
        XCTAssertEqual(paths.filter { $0 == "/unavailable" }.count, 1)
        XCTAssertEqual(paths.filter { $0 == "/image/202" }.count, 1)
        XCTAssertEqual(paths.filter { $0 == "/image/200" }.count, 1)
        XCTAssertFalse(paths.contains("/view/1"))
        XCTAssertFalse(paths.contains("/view/301"))
        XCTAssertLessThan(try XCTUnwrap(paths.firstIndex(of: "/image/2")),
                          try XCTUnwrap(paths.firstIndex(of: "/view/180")))
    }

    func testDirectOnlyManifestKeepsValidTailAfterExpiredPrefix() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 12, path: nil)
        for index in 2...12 {
            item.remoteImageURLs[index] = URL(string: index < 10
                ? "https://gallery.invalid/expired" : "https://gallery.invalid/ok/\(index)")
        }
        var written = [Int]()
        do {
            try await worker.downloadMissingPages(of: item) { written.append($0.index) }
            XCTFail("Expected expired links")
        } catch let failures as GalleryPageFailures {
            XCTAssertEqual(Set(failures.reasons.keys), Set(2...9))
            GalleryCacheManager.recordDownloadFailure(failures, in: &item)
            let restored = try JSONDecoder().decode(GalleryCacheItem.self, from: JSONEncoder().encode(item))
            XCTAssertEqual(restored.status, .failed)
            XCTAssertEqual(restored.remoteImageURLs[2]?.path, "/expired")
        }
        XCTAssertEqual(written, [10, 11, 12])
        XCTAssertEqual(GalleryDownloadProtocol.requests.filter { $0 == "/expired" }.count, 8)
    }

    func testDirectOnlyManifestSkipsGapsWithoutLosingKnownPages() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 12, path: nil)
        item.imageQuality = .original
        item.originalImageURLs[11] = URL(string: "https://gallery.invalid/original/11")
        item.remoteImageURLs[12] = URL(string: "https://gallery.invalid/ok/12")
        var written = [Int]()
        do {
            try await worker.downloadMissingPages(of: item) { written.append($0.index) }
            XCTFail("Expected missing links")
        } catch let failures as GalleryPageFailures {
            XCTAssertEqual(Set(failures.reasons.keys), Set(3...10))
        }
        XCTAssertEqual(written, [2, 11, 12])
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/002.jpg", "/original/11", "/ok/12"])
    }

    func testDirectOnlyManifestBoundsDeadLinksAndDoesNotInventFailures() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 300, path: nil)
        for index in 2...300 {
            item.remoteImageURLs[index] = URL(string: "https://gallery.invalid/expired")
        }
        do {
            try await worker.downloadMissingPages(of: item) { _ in XCTFail("Invalid page") }
            XCTFail("Expected expiry errors")
        } catch let failures as GalleryPageFailures {
            XCTAssertEqual(Set(failures.reasons.keys), Set(2...25))
        }
        XCTAssertEqual(GalleryDownloadProtocol.requests.count, 24)
    }

    func testDirectOnlyManifestRetriesScatteredTransientFailures() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 17, path: nil)
        for index in 2...17 {
            let segment = index.isMultiple(of: 2) ? "transient" : "ok"
            item.remoteImageURLs[index] = URL(string: "https://gallery.invalid/\(segment)/\(index)")
        }
        var written = [Int]()
        try await worker.downloadMissingPages(of: item) { written.append($0.index) }
        XCTAssertEqual(written.sorted(), Array(2...17))
        XCTAssertEqual(GalleryDownloadProtocol.requests.count, 24)
    }

    func testDirectOnlyManifestStandardQualityAndSinglePageRetry() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 3, path: nil)
        item.originalImageURLs[2] = URL(string: "https://gallery.invalid/original/2")
        item.remoteImageURLs[2] = URL(fileURLWithPath: "/invalid")
        item.remoteImageURLs[3] = URL(string: "https://gallery.invalid/image/201")
        var written = [Int]()
        do {
            try await worker.downloadMissingPages(of: item) { written.append($0.index) }
            XCTFail("Standard quality must not use an original-only link")
        } catch let failures as GalleryPageFailures {
            XCTAssertEqual(Set(failures.reasons.keys), [2])
            GalleryCacheManager.recordDownloadFailure(failures, in: &item)
        }
        XCTAssertEqual(written, [3])
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/image/201", "/image/201"])
        item.imageQuality = .original
        item.retryPage = 2
        try await worker.downloadMissingPages(of: item) { written.append($0.index) }
        XCTAssertEqual(written, [3, 2])
        XCTAssertEqual(GalleryDownloadProtocol.requests.last, "/original/2")
    }

    func testRateLimitRetainsEarlierPageFailuresWithoutRetrying() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 4)
        item.remoteImageURLs[2] = URL(string: "https://gallery.invalid/expired")
        item.remoteImageURLs[3] = URL(string: "https://gallery.invalid/blocked")
        item.remoteImageURLs[4] = URL(string: "https://gallery.invalid/ok/4")
        do {
            try await worker.downloadMissingPages(of: item) { _ in XCTFail("Should stop before page 4") }
            XCTFail("Expected HTTP rejection")
        } catch let failures as GalleryPageFailures {
            XCTAssertEqual(Set(failures.reasons.keys), [2, 3])
            GalleryCacheManager.recordDownloadFailure(failures, in: &item)
            XCTAssertEqual(item.errorDescription, "#3 · HTTP 429")
            XCTAssertEqual(item.pageFailures?[3], "HTTP 429")
            XCTAssertNotNil(item.pageFailures?[2])
            XCTAssertEqual(Set(item.remoteImageURLs.keys), [4])
        }
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/expired", "/blocked"])
    }

    func testResumeRefreshesABatchOfExpiredLegacyLinks() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 30)
        for index in 2...30 {
            item.remoteImageURLs[index] = URL(string: "https://gallery.invalid/expired")
        }
        var written = [Int]()
        try await worker.downloadMissingPages(of: item) { written.append($0.index) }
        XCTAssertEqual(written.sorted(), Array(2...30))
        let paths = GalleryDownloadProtocol.requests
        XCTAssertLessThan(paths.filter { $0 == "/expired" }.count, 29)
        XCTAssertEqual(paths.filter { $0 == "/gallery" }.count, 1)
    }

    func testReaderPublishesReadyLinkWhileNeighborIsStillWaiting() async throws {
        let worker = downloader(concurrency: 2)
        defer { worker.session.invalidateAndCancel() }
        var received = [Int]()
        try await worker.resolveReaderPages([
            1: URL(string: "https://gallery.invalid/image/200")!,
            2: URL(string: "https://gallery.invalid/view/2")!
        ], startingAt: 1) { page in
            received.append(page.index)
            for _ in 0..<100 where !GalleryDownloadProtocol.hasSlowPage {
                try? await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(GalleryDownloadProtocol.hasSlowPage)
            GalleryDownloadProtocol.releaseSlowPage()
        }
        XCTAssertEqual(received, [2])
        XCTAssertEqual(GalleryDownloadProtocol.requests.filter { $0 == "/image/200" }.count, 1)
    }

    func testCancelledListStopsInFlightURLSessionTask() async throws {
        struct SlowList: GalleryListRequest {
            let publisher: AnyPublisher<Data, AppError>
        }
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "https://gallery.invalid/image/200"))
        let request = SlowList(publisher: worker.session.dataTaskPublisher(for: url)
            .retry(3).map(\.data).mapError { _ in AppError.networkingFailed }.eraseToAnyPublisher())
        let task = Task { await request.response() }
        for _ in 0..<100 where !GalleryDownloadProtocol.hasSlowPage {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(GalleryDownloadProtocol.hasSlowPage)
        task.cancel()
        for _ in 0..<100 where GalleryDownloadProtocol.hasSlowPage {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(GalleryDownloadProtocol.hasSlowPage)
        GalleryDownloadProtocol.releaseSlowPage()
        let result = await task.value
        if case .success = result { XCTFail("Cancelled request returned a page") }
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/image/200"])
    }

    func testReaderCancellationStopsOutstandingPageRequests() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        let task = Task {
            try await worker.resolveReaderPages(
                [1: URL(string: "https://gallery.invalid/image/200")!], startingAt: 1
            ) { _ in XCTFail("Cancelled page should not be delivered") }
        }
        for _ in 0..<100 where !GalleryDownloadProtocol.hasSlowPage {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(GalleryDownloadProtocol.hasSlowPage)
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testCancellingReaderRetryStopsActiveTransfer() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        let url = URL(string: "https://gallery.invalid/image/200")!
        let request = GalleryNormalImageURLRefetchRequest(
            index: 200, pageNum: 4, galleryURL: url, thumbnailURL: url, storedImageURL: url, session: worker.session
        )
        let task = Task { await request.response() }
        for _ in 0..<100 where !GalleryDownloadProtocol.hasSlowPage {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(GalleryDownloadProtocol.hasSlowPage)
        task.cancel()
        for _ in 0..<100 where GalleryDownloadProtocol.hasSlowPage {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(GalleryDownloadProtocol.hasSlowPage)
        GalleryDownloadProtocol.releaseSlowPage()
        if case .success = await task.value { XCTFail("Cancelled retry returned a page") }
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/image/200"])
    }

    func testReaderRetryUsesFreshLinkWithoutRequiringAlternateServer() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        let base = URL(string: "https://gallery.invalid/")!
        func retry(_ page: Int, _ previous: String) async throws -> URL? {
            let request = GalleryNormalImageURLRefetchRequest(
                index: page, pageNum: 0, galleryURL: base.appendingPathComponent("gallery"),
                thumbnailURL: base.appendingPathComponent("view/\(page)"),
                storedImageURL: base.appendingPathComponent(previous), session: worker.session
            )
            let result = await request.response()
            return try result.get().0[page]
        }
        let renewed = try await retry(1, "expired")
        XCTAssertEqual(renewed?.path, "/image/1")
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/view/1"])
        let alternate = try await retry(202, "unavailable")
        XCTAssertEqual(alternate?.path, "/image/202")
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/view/1", "/view/202", "/view/202"])
    }

    func testReaderKeepsResolvedLinksWhenOneNeighborCannotBeParsed() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var pages = [GalleryPageDownloader.ResolvedPage]()
        try await worker.resolveReaderPages([
            1: URL(string: "https://gallery.invalid/view/1")!,
            2: URL(string: "https://gallery.invalid/broken")!
        ], startingAt: 1) { pages.append($0) }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages.first?.index, 1)
        XCTAssertEqual(pages.first?.image, URL(string: "https://gallery.invalid/image/1"))
        XCTAssertNil(pages.first?.original)
    }

    func testPauseWhileWaitingAndResumeSkipsFinishedPages() async throws {
        let worker = downloader(concurrency: 2)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 3)
        item.remoteImageURLs = [
            2: URL(string: "https://gallery.invalid/image/200")!,
            3: URL(string: "https://gallery.invalid/image/3")!
        ]
        let snapshot = item
        let task = Task {
            try await worker.downloadMissingPages(of: snapshot) { page in
                XCTAssertEqual(page.index, 3)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await task.value
            XCTFail("Cancellation should propagate")
        } catch is CancellationError {}
        item.pageFiles[3] = "003.png"
        item.remoteImageURLs[2] = URL(string: "https://gallery.invalid/image/2")
        var resumed = [Int]()
        try await worker.downloadMissingPages(of: item) { resumed.append($0.index) }
        XCTAssertEqual(resumed, [2])
        XCTAssertEqual(GalleryDownloadProtocol.requests.filter { $0 == "/image/3" }.count, 1)
    }

    func testOriginalFallbackAndMPVSkipExistingFiles() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem()
        item.imageQuality = .original
        item.originalImageURLs[2] = URL(string: "https://gallery.invalid/missing-original")
        var written = [Int]()
        try await worker.downloadMissingPages(of: item) { written.append($0.index) }
        XCTAssertEqual(written, [2])
        XCTAssertEqual(GalleryDownloadProtocol.requests, ["/missing-original", "/002.jpg"])
        item = makeCacheItem(path: "multi")
        item.remoteImageURLs = [:]
        try await worker.downloadMissingPages(of: item) { written.append($0.index) }
        XCTAssertEqual(written, [2, 2])
        XCTAssertTrue(GalleryDownloadProtocol.requests.contains("/mpv/1"))
        XCTAssertEqual(GalleryDownloadProtocol.requests.last, "/image/2")
    }

    func testRateLimitStopsQueueWithoutRetrying() async throws {
        let worker = downloader(concurrency: 1)
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem()
        item.remoteImageURLs[2] = URL(string: "https://gallery.invalid/blocked")
        do {
            try await worker.downloadMissingPages(of: item) { _ in XCTFail("Rate limit stored as a page") }
            XCTFail("Expected HTTP error")
        } catch {
            XCTAssertEqual(GalleryDownloadProtocol.requests, ["/blocked"])
        }
    }

    func testRetriesRetainEveryFailedPage() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(pageCount: 3, path: "invalid")
        item.remoteImageURLs[2] = URL(string: "https://gallery.invalid/broken")
        do {
            try await worker.downloadMissingPages(of: item) { _ in XCTFail("Invalid page stored") }
            XCTFail("Expected image errors")
        } catch let failures as GalleryPageFailures {
            XCTAssertEqual(Set(failures.reasons.keys), [2, 3])
            item.pageFailures = failures.reasons.mapValues { $0.localizedDescription }
            let restored = try JSONDecoder().decode(GalleryCacheItem.self, from: JSONEncoder().encode(item))
            XCTAssertEqual(restored.pageFailures, item.pageFailures)
        }
    }

    func testInvalidImageNeverReachesDiskAndRetriesAreBounded() async throws {
        let worker = downloader()
        defer { worker.session.invalidateAndCancel() }
        var item = makeCacheItem(path: "invalid")
        item.remoteImageURLs[2] = URL(string: "https://gallery.invalid/broken")
        do {
            try await worker.downloadMissingPages(of: item) { _ in XCTFail("Invalid page stored") }
            XCTFail("Expected image error")
        } catch {
            XCTAssertEqual(GalleryDownloadProtocol.requests.filter { $0 == "/broken" }.count, 3)
        }
    }

    private func makeCacheItem(
        gid: String = "123456",
        folderName: String = "123456 - Gallery",
        pageCount: Int = 2,
        path: String? = "gallery"
    ) -> GalleryCacheItem {
        let date = Date(timeIntervalSince1970: 100)
        let gallery = Gallery(
            gid: gid,
            token: "token",
            title: "Gallery",
            rating: 4,
            tags: [],
            category: .manga,
            uploader: "Uploader",
            pageCount: pageCount,
            postedDate: date,
            coverURL: nil,
            galleryURL: path.flatMap { URL(string: "https://gallery.invalid/\($0)") }
        )
        let detail = GalleryDetail(
            gid: gid,
            title: "Gallery",
            isFavorited: false,
            visibility: .yes,
            rating: 4,
            userRating: 0,
            ratingCount: 1,
            category: .manga,
            language: .english,
            uploader: "Uploader",
            postedDate: date,
            coverURL: nil,
            favoritedCount: 0,
            pageCount: pageCount,
            sizeCount: 2,
            sizeType: "MB",
            torrentCount: 0
        )
        return GalleryCacheItem(
            gallery: gallery,
            detail: detail,
            folderName: folderName,
            pageCount: pageCount,
            createdDate: date,
            directoryIdentifier: UUID(
                uuidString: "00000000-0000-0000-0000-000000000001"
            ),
            status: .paused,
            imageQuality: .standard,
            updatedDate: date,
            byteCount: 1,
            errorDescription: nil,
            coverFileName: "001.jpg",
            pageFiles: [1: "001.jpg"],
            pageIdentifiers: [
                1: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
            ],
            remoteImageURLs: [2: URL(string: "https://example.com/002.jpg")!],
            originalImageURLs: [:]
        )
    }
}
