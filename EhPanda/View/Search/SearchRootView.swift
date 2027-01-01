//
//  SearchRootView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct SearchRootView: View {
    @Bindable private var store: StoreOf<SearchRootReducer>
    @State private var pendingFilter: Filter?
    @State private var isSearchPresented = false
    @State private var pendingQuickSearch: String?
    @State private var pendingPreset: SavedGallerySearch?
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator
    private let embedsInNavigationStack: Bool

    init(
        store: StoreOf<SearchRootReducer>,
        user: User, setting: Binding<Setting>, blurRadius: Double, tagTranslator: TagTranslator,
        embedsInNavigationStack: Bool = true
    ) {
        self.store = store
        self.user = user
        _setting = setting
        self.blurRadius = blurRadius
        self.tagTranslator = tagTranslator
        self.embedsInNavigationStack = embedsInNavigationStack
    }

    var body: some View {
        navigationContent
            .navigationDestination(isPresented: $store.route.sending(\.setNavigation).search) {
                SearchView(
                    store: store.scope(state: \.searchState, action: \.search),
                    user: user, setting: $setting,
                    blurRadius: blurRadius, tagTranslator: tagTranslator
                )
            }
            .navigationDestination(item: $store.route.sending(\.setNavigation).visual) { results in
                VisualResultsView(
                    results: results, user: user, setting: $setting,
                    blurRadius: blurRadius, tagTranslator: tagTranslator
                ) { query in
                    // A submit can arrive during dismissal or after a different intent took over.
                    guard results.scope.isCurrent, store.route == .visual(results) else { return }
                    submitSearch(query)
                }
            }
            .navigationDestination(isPresented: $store.route.sending(\.setNavigation).history) {
                HistoryView(
                    store: store.scope(state: \.historyState, action: \.history),
                    user: user, setting: $setting,
                    blurRadius: blurRadius, tagTranslator: tagTranslator,
                    embedsInNavigationStack: false
                )
            }
            .adaptiveGalleryDetail(
                selection: $store.route.sending(\.setNavigation).detail,
                blurRadius: blurRadius
            ) { gid in
                GalleryDetailContainer(
                    gid: gid,
                    user: user,
                    setting: $setting,
                    blurRadius: blurRadius,
                    tagTranslator: tagTranslator
                )
            }
            .embeddedInNavigationStack(embedsInNavigationStack)
    }

    private var navigationContent: some View {
        ScrollView(showsIndicators: false) {
            SavedSearches(
                open: { store.send(.restore($0)) },
                search: submitSearch
            )
            SuggestionsPanel(
                historyKeywords: store.historyKeywords.reversed(),
                historyGalleries: store.historyGalleries,
                quickSearchWords: store.quickSearchWords,
                navigateGalleryAction: { store.send(.setNavigation(.detail($0))) },
                navigateHistoryAction: { store.send(.setNavigation(.history)) },
                searchKeywordAction: submitSearch,
                removeKeywordAction: { store.send(.removeHistoryKeyword($0)) }
            )
        }
        .sheet(item: $store.route.sending(\.setNavigation).filters, onDismiss: {
            guard let filter = pendingFilter else { return }
            pendingFilter = nil
            store.send(.applyFilter(filter))
            isSearchPresented = false
        }) { _ in
            FiltersView(store.defaultFilter, range: .search,
                        needsCondition: TagSuggestionEngine.submittedText(store.keyword).isEmpty) {
                pendingFilter = $0
            }
            .autoBlur(radius: blurRadius).environment(\.inSheet, true)
        }
        .sheet(item: $store.route.sending(\.setNavigation).quickSearch, onDismiss: submitQuickSearch) { _ in
            QuickSearchView(
                store: store.scope(state: \.quickSearchState, action: \.quickSearch),
                openSaved: { preset in
                    pendingPreset = preset
                    store.send(.setNavigation(nil))
                }
            ) { keyword in
                pendingQuickSearch = keyword
                store.send(.setNavigation(nil))
            }
            .accentColor(setting.accentColor)
            .autoBlur(radius: blurRadius)
        }
        .gallerySearch(
            text: $store.keyword,
            isPresented: $isSearchPresented,
            tagTranslator: tagTranslator,
            setting: setting
        )
        .onSubmit(of: .search) {
            submitSearch(store.keyword)
        }
        .onAppear { store.send(.setRootVisible(true)) }
        .onDisappear { store.send(.setRootVisible(false)) }
        .task {
            await Task.yield()
            isSearchPresented = false
        }
        .toolbar(content: toolbar)
        .appNavigationTitle(L10n.Localizable.SearchView.Title.search, isRoot: embedsInNavigationStack)
    }

    private func submitQuickSearch() {
        if let preset = pendingPreset {
            pendingPreset = nil
            store.send(.restore(preset))
            return
        }
        guard let keyword = pendingQuickSearch else { return }
        pendingQuickSearch = nil
        submitSearch(keyword)
    }

    private func submitSearch(_ keyword: String) {
        isSearchPresented = false
        store.send(.submitSearch(keyword))
    }

    private func toolbar() -> some ToolbarContent {
        CustomToolbarItem(tint: .primary) {
            #if IN_APP_IMAGE_SEARCH
            if setting.enablesVisualSearch {
                VisualSearchButton { results in
                    isSearchPresented = false
                    store.send(.setNavigation(.visual(results)))
                }
            }
            #endif
            FiltersButton(count: store.defaultFilter.criteria.count) {
                store.send(.setNavigation(.filters()))
            }
            QuickSearchButton {
                store.send(.setNavigation(.quickSearch()))
            }
        }
    }
}

// MARK: SuggestionsPanel
private struct SuggestionsPanel: View {
    let historyKeywords: [String]
    let historyGalleries: [Gallery]
    let quickSearchWords: [QuickSearchWord]
    let navigateGalleryAction: (String) -> Void
    let navigateHistoryAction: () -> Void
    let searchKeywordAction: (String) -> Void
    let removeKeywordAction: (String) -> Void

    var body: some View {
        ZStack {
            VStack {
                if !quickSearchWords.isEmpty {
                    QuickSearchWordsSection(
                        quickSearchWords: quickSearchWords,
                        searchAction: searchKeywordAction
                    )
                }
                if !historyKeywords.isEmpty {
                    HistoryKeywordsSection(
                        keywords: historyKeywords,
                        searchAction: searchKeywordAction,
                        removeAction: removeKeywordAction
                    )
                }
                if !historyGalleries.isEmpty {
                    HistoryGalleriesSection(
                        galleries: historyGalleries,
                        showAllAction: navigateHistoryAction,
                        navigationAction: navigateGalleryAction
                    )
                }
            }
        }
        .animation(.default, value: quickSearchWords)
        .animation(.default, value: historyGalleries)
        .animation(.default, value: historyKeywords)
        .padding(.vertical)
    }
}

// MARK: QuickSearchWordsSection
private struct QuickSearchWordsSection: View {
    let quickSearchWords: [QuickSearchWord]
    let searchAction: (String) -> Void

    private var keywords: [WrappedKeyword] {
        quickSearchWords
            .map({ .init(keyword: $0.content, displayText: $0.name) })
            .removeDuplicates()
    }

    var body: some View {
        SubSection(title: L10n.Localizable.SearchView.Section.Title.quickSearch, showAll: false) {
            DoubleVerticalKeywordsStack(keywords: keywords, searchAction: searchAction)
        }
    }
}

// MARK: HistoryKeywordsSection
private struct HistoryKeywordsSection: View {
    private let keywords: [String]
    private let searchAction: (String) -> Void
    private let removeAction: ((String) -> Void)

    init(keywords: [String], searchAction: @escaping (String) -> Void, removeAction: @escaping (String) -> Void) {
        self.keywords = keywords
        self.searchAction = searchAction
        self.removeAction = removeAction
    }

    var body: some View {
        SubSection(title: L10n.Localizable.SearchView.Section.Title.recentlySearched, showAll: false) {
            DoubleVerticalKeywordsStack(
                keywords: keywords.map(WrappedKeyword.init),
                searchAction: searchAction,
                removeAction: removeAction
            )
        }
    }
}

private struct DoubleVerticalKeywordsStack: View {
    private let keywords: [WrappedKeyword]
    private let searchAction: (String) -> Void
    private let removeAction: ((String) -> Void)?

    init(
        keywords: [WrappedKeyword],
        searchAction: @escaping (String) -> Void,
        removeAction: ((String) -> Void)? = nil
    ) {
        self.keywords = keywords
        self.searchAction = searchAction
        self.removeAction = removeAction
    }

    var singleKeywords: [WrappedKeyword] {
        .init(keywords.prefix(min(keywords.count, 10)))
    }
    var doubleKeywords: ([WrappedKeyword], [WrappedKeyword]) {
        var leadingKeywords = [WrappedKeyword]()
        var trailingKeywords = [WrappedKeyword]()
        keywords.enumerated().forEach { (index, keyword) in
            guard index < 20 else { return }
            if index % 2 == 0 {
                leadingKeywords.append(keyword)
            } else {
                trailingKeywords.append(keyword)
            }
        }
        return (leadingKeywords, trailingKeywords)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 30) {
            if !DeviceUtil.isPad {
                VerticalKeywordsStack(
                    keywords: singleKeywords,
                    searchAction: searchAction,
                    removeAction: removeAction
                )
            } else {
                let (leadingKeywords, trailingKeywords) = doubleKeywords
                VerticalKeywordsStack(
                    keywords: leadingKeywords,
                    searchAction: searchAction,
                    removeAction: removeAction
                )
                VerticalKeywordsStack(
                    keywords: trailingKeywords,
                    searchAction: searchAction,
                    removeAction: removeAction
                )
            }
        }
        .padding()
    }
}

private struct VerticalKeywordsStack: View {
    private let keywords: [WrappedKeyword]
    private let searchAction: (String) -> Void
    private let removeAction: ((String) -> Void)?

    init(keywords: [WrappedKeyword], searchAction: @escaping (String) -> Void, removeAction: ((String) -> Void)?) {
        self.keywords = keywords
        self.searchAction = searchAction
        self.removeAction = removeAction
    }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(keywords, id: \.self) { keyword in
                VStack(alignment: .leading, spacing: 10) {
                    KeywordCell(wrappedKeyword: keyword, searchAction: searchAction, removeAction: removeAction)
                    Divider().opacity(keyword == keywords.last ? 0 : 1)
                }
            }
        }
    }
}

private struct KeywordCell: View {
    @SearchFavoritesStorage private var favorites
    private let wrappedKeyword: WrappedKeyword
    private let searchAction: (String) -> Void
    private let removeAction: ((String) -> Void)?

    init(wrappedKeyword: WrappedKeyword, searchAction: @escaping (String) -> Void, removeAction: ((String) -> Void)?) {
        self.wrappedKeyword = wrappedKeyword
        self.searchAction = searchAction
        self.removeAction = removeAction
    }

    var title: String {
        wrappedKeyword.displayText.isEmpty ? wrappedKeyword.keyword : wrappedKeyword.displayText
    }

    var body: some View {
        HStack(spacing: 20) {
            Button {
                searchAction(wrappedKeyword.keyword)
            } label: {
                Image(systemSymbol: .magnifyingglass)

                Text(title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
            .tint(.primary)

            if removeAction != nil {
                let pinned = favorites.pinned.contains(wrappedKeyword.keyword)
                Button {
                    favorites.togglePin(wrappedKeyword.keyword)
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .accessibilityLabel(pinned ? L10n.Localizable.Beta.unpin : L10n.Localizable.Beta.pin)
                }
                Button {
                    removeAction?(wrappedKeyword.keyword)
                } label: {
                    Image(systemSymbol: .xmark)
                        .imageScale(.small)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

// MARK: HistoryGalleriesSection
private struct HistoryGalleriesSection: View {
    private let galleries: [Gallery]
    private let showAllAction: () -> Void
    private let navigationAction: (String) -> Void

    init(
        galleries: [Gallery],
        showAllAction: @escaping () -> Void,
        navigationAction: @escaping (String) -> Void
    ) {
        self.galleries = galleries
        self.showAllAction = showAllAction
        self.navigationAction = navigationAction
    }

    var body: some View {
        SubSection(
            title: L10n.Localizable.SearchView.Section.Title.recentlySeen,
            showAll: true,
            showAllAction: showAllAction
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(galleries) { gallery in
                        Button {
                            navigationAction(gallery.id)
                        } label: {
                            GalleryHistoryCell(gallery: gallery)
                                .tint(.primary).multilineTextAlignment(.leading)
                        }
                        .galleryContextMenu(gallery: gallery)
                    }
                    .withHorizontalSpacing()
                }
            }
        }
    }
}

// MARK: Definition
private struct WrappedKeyword: Hashable {
    let keyword: String
    let displayText: String

    init(keyword: String, displayText: String) {
        self.keyword = keyword
        self.displayText = displayText
    }

    init(keyword: String) {
        self.init(keyword: keyword, displayText: .init())
    }
}

@propertyWrapper
struct SearchFavoritesStorage: DynamicProperty {
    @AppStorage("search.favorites.v1") private var data = Data()
    var wrappedValue: SearchFavorites {
        get { (try? JSONDecoder().decode(SearchFavorites.self, from: data)) ?? .init() }
        nonmutating set {
            if let encoded = try? JSONEncoder().encode(newValue) { data = encoded }
        }
    }
}

private struct SavedSearches: View {
    @SearchFavoritesStorage private var favorites
    let open: (SavedGallerySearch) -> Void
    let search: (String) -> Void

    var body: some View {
        let saved = favorites
        if !saved.pinned.isEmpty || !saved.searches.isEmpty {
            SubSection(title: L10n.Localizable.Beta.saved, showAll: false) {
                VStack(spacing: 12) {
                    ForEach(saved.pinned, id: \.self) { query in
                        HStack {
                            Button { search(query) } label: {
                                Label(saved.aliases?[query] ?? query, systemImage: "pin.fill").lineLimit(2)
                            }
                            Spacer()
                            Button(L10n.Localizable.Beta.unpin, systemImage: "pin.slash") {
                                favorites.togglePin(query)
                            }.labelStyle(.iconOnly)
                        }
                    }
                    ForEach(saved.searches) { preset in
                        HStack {
                            Button { open(preset) } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(preset.title).lineLimit(2)
                                        Text(preset.subtitle)
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                } icon: { Image(systemName: "bookmark.fill") }
                            }
                            Spacer()
                            Button(L10n.Localizable.ConfirmationDialog.Button.delete, systemImage: "trash",
                                   role: .destructive) { favorites.searches.removeAll { $0.id == preset.id } }
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.horizontal)
            }
        }
    }
}

extension View {
    func saveGallerySearch(query: String, filter: Filter, sort: GallerySearchOrder,
                           presented: Binding<Bool>) -> some View {
        modifier(SaveSearch(query: query, filter: filter, sort: sort, presented: presented))
    }
}

private struct SaveSearch: ViewModifier {
    let query: String
    let filter: Filter
    let sort: GallerySearchOrder
    @Binding var presented: Bool
    @SearchFavoritesStorage private var favorites
    @State private var name = ""

    func body(content: Content) -> some View {
        content.alert(L10n.Localizable.Beta.save, isPresented: $presented) {
            TextField(L10n.Localizable.QuickSearchView.Title.name, text: $name)
            Button(L10n.Localizable.DownloadGroups.save) {
                favorites.save(.init(query: query, filter: filter, sort: sort,
                                     name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
                name = ""
            }
            Button(role: .cancel) { name = "" }
        } message: {
            Text(verbatim: [query, filter.summary].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }
}

struct SearchRootView_Previews: PreviewProvider {
    static var previews: some View {
        SearchRootView(
            store: .init(initialState: .init(), reducer: SearchRootReducer.init),
            user: .init(),
            setting: .constant(.init()),
            blurRadius: 0,
            tagTranslator: .init()
        )
    }
}
