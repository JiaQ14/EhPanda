//
//  DetailSearchView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct DetailSearchView: View {
    @Bindable private var store: StoreOf<DetailSearchReducer>
    @State private var isSearchPresented = false
    @State private var savingSearch = false
    private let keyword: String
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator

    init(
        store: StoreOf<DetailSearchReducer>,
        keyword: String, user: User, setting: Binding<Setting>, blurRadius: Double, tagTranslator: TagTranslator
    ) {
        self.store = store
        self.keyword = keyword
        self.user = user
        _setting = setting
        self.blurRadius = blurRadius
        self.tagTranslator = tagTranslator
    }

    var body: some View {
        GenericList(
            galleries: store.results.displayed,
            setting: setting,
            translationRevision: tagTranslator.renderRevision,
            datasetIdentity: GalleryQueryID(
                keyword: store.lastKeyword, filter: store.committedFilter, sort: store.results.sort
            ),
            pageNumber: store.results.pageNumber,
            loadingState: store.loadingState,
            footerLoadingState: store.footerLoadingState,
            fetchAction: { await store.send(.fetchGalleries()).finish() },
            fetchMoreAction: { store.send(.fetchMoreGalleries) },
            navigateAction: { store.send(.setNavigation(.detail($0))) },
            translateAction: {
                tagTranslator.lookup(word: $0, returnOriginal: !setting.translatesTags)
            }
        )
        .galleryFilters(store.committedFilter) { store.send(.applyFilter($0)) }
        .sheet(item: $store.route.sending(\.setNavigation).quickSearch) { _ in
            QuickSearchView(
                store: store.scope(state: \.quickDetailSearchState, action: \.quickSearch),
                openSaved: { store.send(.loadPreset($0)) }
            ) { keyword in
                store.send(.setNavigation(nil))
                store.send(.fetchGalleries(keyword))
            }
            .accentColor(setting.accentColor)
            .autoBlur(radius: blurRadius)
        }
        .sheet(item: $store.route.sending(\.setNavigation).filters) { _ in
            FiltersView(store.committedFilter, range: .search) { store.send(.applyFilter($0)) }
                .accentColor(setting.accentColor).autoBlur(radius: blurRadius)
        }
        .gallerySearch(
            text: $store.keyword,
            isPresented: $isSearchPresented,
            tagTranslator: tagTranslator,
            setting: setting
        )
        .onSubmit(of: .search) {
            store.send(.fetchGalleries(store.keyword))
        }
        .onAppear {
            if store.requestRevision == 0 {
                DispatchQueue.main.async {
                    store.send(.fetchGalleries(keyword))
                }
            }
        }
        .toolbar(content: toolbar)
        .saveGallerySearch(
            query: store.lastKeyword, filter: store.committedFilter, sort: store.results.sort, presented: $savingSearch
        )
        .appNavigationTitle(store.lastKeyword.isEmpty ? L10n.Localizable.SearchView.Title.search : store.lastKeyword)
        .adaptiveGalleryDetail(
            selection: $store.route.sending(\.setNavigation).detail,
            blurRadius: blurRadius
        ) { gid in
            DetailView(
                store: store.scope(state: \.detailState.wrappedValue!, action: \.detail),
                gid: gid, user: user, setting: $setting,
                blurRadius: blurRadius, tagTranslator: tagTranslator
            )
        }
    }

    private func toolbar() -> some ToolbarContent {
        CustomToolbarItem {
            FiltersButton(count: store.committedFilter.criteria.count) {
                store.send(.setNavigation(.filters()))
            }
            ToolbarFeaturesMenu {
                GalleryDisplayPicker(mode: $setting.listDisplayMode)
                    .pickerStyle(.inline)
                Divider()
                GallerySearchOrderPicker(selection: $store.results.sort)
                    .pickerStyle(.menu)
                Button(L10n.Localizable.Beta.save, systemImage: "bookmark") { savingSearch = true }
                    .disabled(store.lastKeyword.isEmpty && !store.committedFilter.isActive)
                QuickSearchButton {
                    store.send(.setNavigation(.quickSearch()))
                }
            }
        }
    }
}

struct DetailSearchView_Previews: PreviewProvider {
    static var previews: some View {
        DetailSearchView(
            store: .init(initialState: .init(), reducer: DetailSearchReducer.init),
            keyword: .init(),
            user: .init(),
            setting: .constant(.init()),
            blurRadius: 0,
            tagTranslator: .init()
        )
    }
}
