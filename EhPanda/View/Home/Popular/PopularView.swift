//
//  PopularView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct PopularView: View {
    @Bindable private var store: StoreOf<PopularReducer>
    @State private var isSearchPresented = false
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator
    private let embedsInNavigationStack: Bool

    init(
        store: StoreOf<PopularReducer>,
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
        let galleries = store.filteredGalleries
        let content =
        GenericList(
            galleries: galleries,
            setting: setting,
            translationRevision: tagTranslator.renderRevision,
            datasetIdentity: GalleryQueryID(keyword: "", filter: store.filter),
            pageNumber: nil,
            loadingState: store.loadingState,
            footerLoadingState: .idle,
            fetchAction: { await store.send(.fetchGalleries).finish() },
            navigateAction: { store.send(.setNavigation(.detail($0))) },
            translateAction: {
                tagTranslator.lookup(word: $0, returnOriginal: !setting.translatesTags)
            }
        )
        .overlay {
            if !store.galleries.isEmpty && galleries.isEmpty {
                ContentUnavailableView(L10n.Localizable.Books.empty, systemImage: "magnifyingglass")
                    .allowsHitTesting(false)
            }
        }
        .galleryFilters(store.filter) { store.send(.applyFilter($0)) }
        .sheet(item: $store.route.sending(\.setNavigation).filters) { _ in
            FiltersView(store.filter, range: .popular) { store.send(.applyFilter($0)) }
                .autoBlur(radius: blurRadius).environment(\.inSheet, true)
        }
        .gallerySearch(
            text: $store.keyword,
            isPresented: $isSearchPresented,
            tagTranslator: tagTranslator,
            setting: setting,
            prompt: Text(L10n.Localizable.Beta.local)
        )
        .onAppear {
            if store.galleries.isEmpty {
                DispatchQueue.main.async {
                    store.send(.fetchGalleries)
                }
            }
        }
        .toolbar(content: toolbar)
        .appNavigationTitle(L10n.Localizable.PopularView.Title.popular, isRoot: embedsInNavigationStack)

        content
            .adaptiveGalleryDetail(
                selection: $store.route.sending(\.setNavigation).detail,
                blurRadius: blurRadius
            ) { gid in
                GalleryDetailContainer(
                    gid: gid, user: user, setting: $setting,
                    blurRadius: blurRadius, tagTranslator: tagTranslator
                )
            }
            .embeddedInNavigationStack(embedsInNavigationStack)
    }
    private func toolbar() -> some ToolbarContent {
        CustomToolbarItem {
            GalleryDisplayPicker(mode: $setting.listDisplayMode)
                .pickerStyle(.menu)
            FiltersButton(count: store.filter.criteria.count) {
                store.send(.setNavigation(.filters()))
            }
        }
    }
}

struct PopularView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            PopularView(
                store: .init(initialState: .init(), reducer: PopularReducer.init),
                user: .init(),
                setting: .constant(.init()),
                blurRadius: 0,
                tagTranslator: .init()
            )
        }
    }
}
