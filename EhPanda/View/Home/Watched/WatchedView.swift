//
//  WatchedView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct WatchedView: View {
    @Bindable private var store: StoreOf<WatchedReducer>
    @State private var isSearchPresented = false
    @State private var managesTags = false
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator
    private let embedsInNavigationStack: Bool

    init(
        store: StoreOf<WatchedReducer>,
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
        let content =
        ZStack {
            if CookieUtil.didLogin {
                Group {
                    if store.galleries.isEmpty, store.loadingState == .failed(.notFound) {
                        WatchedEmptyView(
                            narrowed: store.hasCriteria,
                            manage: { managesTags = true },
                            reset: { store.send(.resetCriteria) },
                            retry: { store.send(.fetchGalleries()) }
                        )
                    } else {
                        galleryList
                    }
                }
                .galleryFilters(store.pagination.filter) { store.send(.applyFilter($0)) }
                .gallerySearch(
                    text: $store.keyword,
                    isPresented: $isSearchPresented,
                    tagTranslator: tagTranslator,
                    setting: setting,
                    prompt: Text(L10n.Localizable.Beta.watched)
                )
                .onSubmit(of: .search) {
                    store.send(.fetchGalleries(store.keyword))
                }
                .onChange(of: store.keyword) { _, keyword in
                    if keyword.isEmpty, !store.pagination.keyword.isEmpty {
                        store.send(.fetchGalleries(""))
                    }
                }
                .toolbar(content: toolbar)
            } else {
                NotLoginView(action: { store.send(.onNotLoginViewButtonTapped) })
            }
        }
        .sheet(isPresented: $managesTags, onDismiss: {
            if CookieUtil.didLogin { store.send(.fetchGalleries()) }
        }) {
            NavigationStack {
                WebView(url: Defaults.URL.myTags)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(L10n.Localizable.Refine.manage)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { managesTags = false }
                        }
                    }
            }
            .autoBlur(radius: blurRadius)
        }
        .sheet(item: $store.route.sending(\.setNavigation).quickSearch) { _ in
            QuickSearchView(
                store: store.scope(state: \.quickSearchState, action: \.quickSearch)
            ) { keyword in
                store.send(.setNavigation(nil))
                store.send(.fetchGalleries(keyword))
            }
            .accentColor(setting.accentColor)
            .autoBlur(radius: blurRadius)
        }
        .sheet(item: $store.route.sending(\.setNavigation).filters) { _ in
            FiltersView(store.pagination.filter, range: .watched) { store.send(.applyFilter($0)) }
                .autoBlur(radius: blurRadius).environment(\.inSheet, true)
        }
        .onAppear {
            if store.galleries.isEmpty && CookieUtil.didLogin {
                DispatchQueue.main.async {
                    store.send(.fetchGalleries())
                }
            }
        }
        .appNavigationTitle(L10n.Localizable.WatchedView.Title.watched, isRoot: embedsInNavigationStack)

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
    private var galleryList: some View {
        GenericList(
            galleries: store.galleries,
            setting: setting,
            translationRevision: tagTranslator.renderRevision,
            datasetIdentity: GalleryQueryID(keyword: store.pagination.keyword, filter: store.pagination.filter),
            pageNumber: store.pageNumber,
            loadingState: store.loadingState,
            footerLoadingState: store.footerLoadingState,
            fetchAction: { await store.send(.fetchGalleries()).finish() },
            fetchMoreAction: { store.send(.fetchMoreGalleries) },
            navigateAction: { store.send(.setNavigation(.detail($0))) },
            translateAction: { tagTranslator.lookup(word: $0, returnOriginal: !setting.translatesTags) }
        )
    }

    private func toolbar() -> some ToolbarContent {
        CustomToolbarItem {
            FiltersButton(count: store.pagination.filter.criteria.count) {
                store.send(.setNavigation(.filters()))
            }
            ToolbarFeaturesMenu {
                GalleryDisplayPicker(mode: $setting.listDisplayMode)
                    .pickerStyle(.inline)
                Divider()
                Button(L10n.Localizable.Refine.manage, systemImage: "tag") { managesTags = true }
                QuickSearchButton {
                    store.send(.setNavigation(.quickSearch()))
                }
            }
        }
    }
}

struct WatchedEmptyView: View {
    let narrowed: Bool
    let manage: () -> Void
    let reset: () -> Void
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(narrowed ? L10n.Localizable.Books.empty : L10n.Localizable.Refine.noUpdates,
                  systemImage: narrowed ? "magnifyingglass" : "tag")
        } description: {
            if !narrowed { Text(L10n.Localizable.Refine.followHint) }
        } actions: {
            if narrowed {
                Button(L10n.Localizable.Refine.clearQuery, systemImage: "arrow.counterclockwise", action: reset)
            } else {
                Button(L10n.Localizable.Refine.manage, systemImage: "tag", action: manage)
            }
            Button(L10n.Localizable.ErrorView.Button.retry, systemImage: "arrow.clockwise", action: retry)
        }
    }
}

struct WatchedView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            WatchedView(
                store: .init(initialState: .init(), reducer: WatchedReducer.init),
                user: .init(),
                setting: .constant(.init()),
                blurRadius: 0,
                tagTranslator: .init()
            )
        }
    }
}
