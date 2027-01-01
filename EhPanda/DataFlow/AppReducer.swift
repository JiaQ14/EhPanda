//
//  AppReducer.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

@Reducer
struct AppReducer {
    private enum CancelID {
        case systemSearchIndex
    }

    @ObservableState
    struct State: Equatable {
        var appRouteState = AppRouteReducer.State()
        var appLockState = AppLockReducer.State()
        var tabBarState = TabBarReducer.State()
        var moreState = MoreReducer.State()
        var homeState = HomeReducer.State()
        var favoritesState = FavoritesReducer.State()
        var cacheState = CacheReducer.State()
        var searchRootState = SearchRootReducer.State()
        var settingState = SettingReducer.State()

        mutating func prepareLoginNavigation(isLoggedIn: Bool) {
            settingState.route = .account
            settingState.accountSettingState.route = isLoggedIn ? nil : .login()
        }

        mutating func navigateToSection(
            _ item: AppNavigationItem,
            usesNativeTabs: Bool = false
        ) {
            moreState.route = nil
            if usesNativeTabs {
                tabBarState.tabBarItemType = item == .more ? .setting : item
                return
            }
            if settingState.setting.phoneTabItems.contains(item) {
                tabBarState.tabBarItemType = item
            } else {
                moreState.route = item
                tabBarState.tabBarItemType = .more
            }
        }

        mutating func reconcileNavigationSelection(usesNativeTabs: Bool) {
            guard !usesNativeTabs,
                  !settingState.setting.phoneTabItems.contains(tabBarState.tabBarItemType)
            else { return }
            navigateToSection(tabBarState.tabBarItemType)
        }

        mutating func restoreInitialNavigationSelection(usesNativeTabs: Bool) {
            guard !usesNativeTabs else { return }
            if tabBarState.tabBarItemType == .home, homeState.route == nil, moreState.route == nil {
                tabBarState.tabBarItemType = settingState.setting.tabBarItems.first ?? .more
            } else {
                reconcileNavigationSelection(usesNativeTabs: false)
            }
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case returnToLibrary
        case onDatabaseReady(String?)
        case onScenePhaseChange(ScenePhase)
        case navigateToSection(AppNavigationItem)
        case consumePendingIntentRoute
        case handleIntentRoute(AppIntentRoute)
        case syncSystemSearchIndex
        case settingChanged(SettingChange)
        case historyCleared

        case appRoute(AppRouteReducer.Action)
        case appLock(AppLockReducer.Action)

        case tabBar(TabBarReducer.Action)
        case more(MoreReducer.Action)
        case setNavigationItems([AppNavigationItem])

        case home(HomeReducer.Action)
        case favorites(FavoritesReducer.Action)
        case cache(CacheReducer.Action)
        case searchRoot(SearchRootReducer.Action)
        case setting(SettingReducer.Action)
    }

    @Dependency(\.databaseClient) private var databaseClient
    @Dependency(\.hapticsClient) private var hapticsClient
    @Dependency(\.cookieClient) private var cookieClient
    @Dependency(\.deviceClient) private var deviceClient

    var body: some Reducer<State, Action> {
        LoggingReducer {
            BindingReducer()
                .onChange(of: \.appRouteState.route) { _, newValue in
                    Reduce({ _, _ in newValue == nil ? .send(.appRoute(.clearSubStates)) : .none })
                }
                .onChange(of: \.settingState.setting) { before, after in
                    Reduce { _, _ in
                        .run { _ in await databaseClient.updateSetting(from: before, to: after) }
                    }
                }

            Reduce { state, action in
                switch action {
                case .binding:
                    return .none

                case .onDatabaseReady(let initialGalleryID):
                    var effects: [Effect<Action>] = [
                        .send(.setting(.loadUserSettings))
                    ]
                    if let initialGalleryID {
                        effects.append(.send(.appRoute(.openGallery(initialGalleryID, nil))))
                    }
                    return .merge(effects)

                case .returnToLibrary:
                    state.navigateToSection(.cache, usesNativeTabs: deviceClient.isPad())
                    if case .detail = state.appRouteState.route { return .send(.appRoute(.setNavigation(nil))) }
                    return .none

                case .navigateToSection(let item):
                    state.navigateToSection(
                        item,
                        usesNativeTabs: deviceClient.isPad()
                    )
                    return .none

                case .onScenePhaseChange(let scenePhase):
                    guard state.settingState.hasLoadedInitialSetting else { return .none }

                    switch scenePhase {
                    case .active:
                        let threshold = state.settingState.setting.autoLockPolicy.rawValue
                        let blurRadius = state.settingState.setting.backgroundBlurRadius
                        return .merge(
                            .send(.appLock(.onBecomeActive(threshold, blurRadius))),
                            .send(.consumePendingIntentRoute),
                            .send(.syncSystemSearchIndex)
                        )

                    case .inactive:
                        let blurRadius = state.settingState.setting.backgroundBlurRadius
                        return .send(.appLock(.onBecomeInactive(blurRadius)))

                    default:
                        return .none
                    }

                case .consumePendingIntentRoute:
                    guard state.settingState.hasLoadedInitialSetting else { return .none }
                    return .run { send in
                        if let route = AppIntentNavigationStore.shared.consume() {
                            await send(.handleIntentRoute(route))
                        }
                    }

                case .handleIntentRoute(let route):
                    switch route {
                    case .section(let section):
                        state.navigateToSection(
                            section.navigationItem,
                            usesNativeTabs: deviceClient.isPad()
                        )
                        return .none

                    case .search(let query):
                        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !query.isEmpty else { return .none }
                        state.navigateToSection(
                            .search,
                            usesNativeTabs: deviceClient.isPad()
                        )
                        return .send(.searchRoot(.submitSearch(query)))

                    case .visual(let results):
                        guard results.scope.isCurrent else { return .none }
                        state.navigateToSection(.search, usesNativeTabs: deviceClient.isPad())
                        return .send(.searchRoot(.setNavigation(.visual(results))))

                    case .gallery(let gid, let readingProgress):
                        return .send(.appRoute(.openGallery(gid, readingProgress)))
                    }

                case .historyCleared:
                    state.homeState.historyState.clearResults()
                    state.searchRootState.historyState.clearResults()
                    state.searchRootState.historyGalleries.removeAll()
                    return .none

                case .settingChanged(let change):
                    guard state.settingState.hasLoadedInitialSetting else { return .none }
                    let current = state.settingState.setting
                    let updated = change.applying(to: current)
                    if updated != current { state.settingState.setting = updated }
                    if current.tabBarItems != updated.tabBarItems {
                        state.reconcileNavigationSelection(usesNativeTabs: deviceClient.isPad())
                    }
                    // The editing window already applied its binding before didSave.
                    if case .visual = state.searchRootState.route {
                        return .send(.searchRoot(.validateVisualScope))
                    }
                    return .none

                case .syncSystemSearchIndex:
                    return .run { _ in
                        try await Task.sleep(for: .milliseconds(500))
                        await SystemSearchIndexService.shared.synchronizeCurrent(using: databaseClient)
                        await GalleryVisualSearchService.shared.refreshIndex()
                    }
                    .cancellable(id: CancelID.systemSearchIndex, cancelInFlight: true)

                case .appRoute(.clearSubStates):
                    var effects = [Effect<Action>]()
                    if deviceClient.isPad() {
                        state.settingState.route = nil
                        effects.append(.send(.setting(.clearSubStates)))
                    }
                    return effects.isEmpty ? .none : .merge(effects)

                case .appRoute:
                    return .none

                case .appLock(.unlockApp):
                    var effects: [Effect<Action>] = [
                        .send(.setting(.fetchGreeting))
                    ]
                    if state.settingState.setting.detectsLinksFromClipboard {
                        effects.append(.send(.appRoute(.detectClipboardURL)))
                    }
                    return .merge(effects)

                case .appLock:
                    return .none

                case .setNavigationItems(let tabBarItems):
                    let before = state.settingState.setting
                    state.settingState.setting.tabBarItems = tabBarItems
                    state.settingState.setting.normalizeNavigationItems()
                    state.reconcileNavigationSelection(usesNativeTabs: deviceClient.isPad())
                    return .run { [after = state.settingState.setting] _ in
                        hapticsClient.generateFeedback(.soft)
                        await databaseClient.updateSetting(from: before, to: after)
                    }

                case .tabBar(.setTabBarItemType(let type)):
                    var effects = [Effect<Action>]()
                    let hapticEffect: Effect<Action> = .run(operation: { _ in hapticsClient.generateFeedback(.soft) })
                    if type == state.tabBarState.tabBarItemType {
                        switch type {
                        case .home:
                            if state.homeState.route != nil {
                                effects.append(.send(.home(.setNavigation(nil))))
                            } else {
                                effects.append(.send(.home(.fetchAllGalleries)))
                            }
                        case .popular:
                            if state.homeState.popularState.route != nil {
                                effects.append(.send(.home(.popular(.setNavigation(nil)))))
                            } else {
                                effects.append(.send(.home(.popular(.fetchGalleries))))
                            }
                        case .watched:
                            if state.homeState.watchedState.route != nil {
                                effects.append(.send(.home(.watched(.setNavigation(nil)))))
                            } else if cookieClient.didLogin {
                                effects.append(.send(.home(.watched(.fetchGalleries()))))
                            }
                        case .history:
                            if state.homeState.historyState.route != nil {
                                effects.append(.send(.home(.history(.setNavigation(nil)))))
                            } else {
                                let preload = state.settingState.setting.preloadsHistoryTags
                                effects.append(.send(.home(.history(.fetchGalleries(preloadTags: preload)))))
                            }
                        case .favorites:
                            if state.favoritesState.route != nil {
                                effects.append(.send(.favorites(.setNavigation(nil))))
                            } else if cookieClient.didLogin {
                                effects.append(.send(.favorites(.fetchGalleries())))
                            }
                        case .cache:
                            if state.cacheState.route != nil {
                                effects.append(.send(.cache(.setNavigation(nil))))
                            }
                        case .search:
                            if state.searchRootState.route != nil {
                                effects.append(.send(.searchRoot(.setNavigation(nil))))
                            } else {
                                effects.append(.send(.searchRoot(.fetchDatabaseInfos)))
                            }
                        case .setting:
                            if state.settingState.route != nil {
                                effects.append(.send(.setting(.setNavigation(nil))))
                            }
                        case .more:
                            if state.moreState.route != nil {
                                effects.append(.send(.more(.setNavigation(nil))))
                            }
                        }
                        effects.append(hapticEffect)
                    }
                    return effects.isEmpty ? .none : .merge(effects)

                case .tabBar:
                    return .none

                case .more:
                    return .none

                case .home(.watched(.onNotLoginViewButtonTapped)), .favorites(.onNotLoginViewButtonTapped):
                    let isLoggedIn = cookieClient.didLogin
                    state.prepareLoginNavigation(isLoggedIn: isLoggedIn)
                    if deviceClient.isPad() {
                        state.moreState.route = nil
                        state.tabBarState.tabBarItemType = .setting
                    } else {
                        state.moreState.route = .setting
                        state.tabBarState.tabBarItemType = .more
                    }
                    return .run(operation: { _ in hapticsClient.generateFeedback(.soft) })

                case .home:
                    return .none

                case .favorites:
                    return .none

                case .cache(.itemsUpdated):
                    return .send(.syncSystemSearchIndex)

                case .cache:
                    return .none

                case .searchRoot:
                    return .none

                case .setting(.loadUserSettingsDone):
                    var effects = [Effect<Action>]()
                    state.restoreInitialNavigationSelection(usesNativeTabs: deviceClient.isPad())
                    let threshold = state.settingState.setting.autoLockPolicy.rawValue
                    let blurRadius = state.settingState.setting.backgroundBlurRadius
                    if threshold >= 0 {
                        state.appLockState.becameInactiveDate = .distantPast
                        effects.append(.send(.appLock(.onBecomeActive(threshold, blurRadius))))
                    }
                    if state.settingState.setting.detectsLinksFromClipboard {
                        effects.append(.send(.appRoute(.detectClipboardURL)))
                    }
                    effects.append(.send(.cache(.onAppear(
                        .init(setting: state.settingState.setting),
                        resumesAutomatically: state.settingState.setting.cacheResumesAutomatically
                    ))))
                    effects.append(.send(.consumePendingIntentRoute))
                    effects.append(.send(.syncSystemSearchIndex))
                    effects.append(
                        .run { _ in
                            await MainActor.run { AppIntentPreferences.update(using: databaseClient.fetchSetting()) }
                        }
                    )
                    return effects.isEmpty ? .none : .merge(effects)

                case .setting(.fetchGreetingDone(let result)):
                    return .send(.appRoute(.fetchGreetingDone(result)))

                case .setting:
                    return .none
                }
            }

            Scope(state: \.appRouteState, action: \.appRoute, child: AppRouteReducer.init)
            Scope(state: \.appLockState, action: \.appLock, child: AppLockReducer.init)
            Scope(state: \.tabBarState, action: \.tabBar, child: TabBarReducer.init)
            Scope(state: \.moreState, action: \.more, child: MoreReducer.init)
            Scope(state: \.homeState, action: \.home, child: HomeReducer.init)
            Scope(state: \.favoritesState, action: \.favorites, child: FavoritesReducer.init)
            Scope(state: \.cacheState, action: \.cache, child: CacheReducer.init)
            Scope(state: \.searchRootState, action: \.searchRoot, child: SearchRootReducer.init)
            Scope(state: \.settingState, action: \.setting, child: SettingReducer.init)
        }
    }
}
