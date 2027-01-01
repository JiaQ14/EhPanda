//
//  SettingView.swift
//  EhPanda
//

import SwiftUI
import SFSafeSymbols
import ComposableArchitecture

struct SettingView: View {
    @Bindable private var store: StoreOf<SettingReducer>
    private let blurRadius: Double
    private let embedsInNavigationStack: Bool

    init(
        store: StoreOf<SettingReducer>,
        blurRadius: Double,
        embedsInNavigationStack: Bool = true
    ) {
        self.store = store
        self.blurRadius = blurRadius
        self.embedsInNavigationStack = embedsInNavigationStack
    }

    // MARK: SettingView
    @ViewBuilder var body: some View {
        if embedsInNavigationStack {
            NavigationStack {
                navigationContent
            }
        } else {
            navigationContent
        }
    }

    private var navigationContent: some View {
        List {
            Section {
                ForEach(primaryRoutes) { route in
                    settingRow(for: route)
                }
            }
            Section {
                settingRow(for: .privacy)
                settingRow(for: .system)
                settingRow(for: .laboratory)
            }
            Section {
                settingRow(for: .about)
            }
        }
        .listStyle(.insetGrouped)
        .modifier(SettingPageLayoutModifier())
        .appNavigationTitle(L10n.Localizable.SettingView.Title.setting, isRoot: embedsInNavigationStack)
        .navigationDestination(item: $store.route.sending(\.setNavigation)) { route in
            settingDestination(for: route)
                .modifier(SettingPageLayoutModifier())
        }
    }

    private var primaryRoutes: [SettingReducer.Route] {
        [.account, .appearance, .general, .reading, .cache, .statistics]
    }

    private func settingRow(for route: SettingReducer.Route) -> some View {
        SettingRow(rowType: route) {
            store.send(.setNavigation($0))
        }
    }
}

// MARK: Navigation
private extension SettingView {
    @ViewBuilder
    func settingDestination(for route: SettingReducer.Route) -> some View {
        switch route {
        case .account:
            AccountSettingView(
                store: store.scope(state: \.accountSettingState, action: \.account),
                galleryHost: $store.setting.galleryHost,
                showsNewDawnGreeting: $store.setting.showsNewDawnGreeting,
                bypassesSNIFiltering: store.setting.bypassesSNIFiltering,
                blurRadius: blurRadius
            )
            .tint(store.setting.accentColor)

        case .general:
            GeneralSettingView(
                store: store.scope(state: \.generalSettingState, action: \.general),
                tagTranslatorLoadingState: store.tagTranslatorLoadingState,
                tagTranslatorEmpty: store.tagTranslator.translations.isEmpty,
                tagTranslatorHasCustomTranslations: store.tagTranslator.hasCustomTranslations,
                enablesTagsExtension: $store.setting.enablesTagsExtension,
                translatesTags: $store.setting.translatesTags,
                showsTagsSearchSuggestion: $store.setting.showsTagsSearchSuggestion,
                showsImagesInTags: $store.setting.showsImagesInTags,
                redirectsLinksToSelectedHost: $store.setting.redirectsLinksToSelectedHost,
                detectsLinksFromClipboard: $store.setting.detectsLinksFromClipboard
            )
            .tint(store.setting.accentColor)

        case .appearance:
            AppearanceSettingView(
                store: store.scope(state: \.appearanceSettingState, action: \.appearance),
                preferredColorScheme: $store.setting.preferredColorScheme,
                accentColor: $store.setting.accentColor,
                appIconType: $store.setting.appIconType,
                listDisplayMode: $store.setting.listDisplayMode,
                showsTagsInList: $store.setting.showsTagsInList,
                listTagsNumberMaximum: $store.setting.listTagsNumberMaximum,
                displaysJapaneseTitle: $store.setting.displaysJapaneseTitle
            )
            .tint(store.setting.accentColor)

        case .reading:
            ReadingSettingView(setting: $store.setting)
            .tint(store.setting.accentColor)

        case .statistics:
            ReadingStatisticsView(statistics: .shared)

        case .cache:
            CacheSettingView(
                store: store.scope(state: \.generalSettingState, action: \.general),
                imageQuality: $store.setting.cacheImageQuality,
                concurrentDownloads: $store.setting.cacheConcurrentDownloads,
                allowsCellularAccess: $store.setting.cacheAllowsCellularAccess,
                resumesAutomatically: $store.setting.cacheResumesAutomatically,
                isRefreshingLibrary: store.isRefreshingCacheLibrary,
                refreshFailed: store.cacheLibraryRefreshFailed,
                refreshLibraryAction: {
                    store.send(.refreshCacheLibrary)
                }
            )
            .tint(store.setting.accentColor)

        case .laboratory:
            LaboratorySettingView(
                store: store.scope(state: \.generalSettingState, action: \.general),
                bypassesSNIFiltering: $store.setting.bypassesSNIFiltering
            )
            .tint(store.setting.accentColor)

        case .privacy:
            PrivacySettings(
                store: store.scope(state: \.generalSettingState, action: \.general),
                autoLockPolicy: $store.setting.autoLockPolicy, backgroundBlurRadius: $store.setting.backgroundBlurRadius
            )
            .tint(store.setting.accentColor)

        case .system:
            SystemSettings(
                enablesSystemContentSearch: $store.setting.enablesSystemContentSearch,
                displaysCoversInSystemSearch: $store.setting.displaysCoversInSystemSearch,
                enablesVisualSearch: $store.setting.enablesVisualSearch,
                visualUploadHost: $store.setting.visualUploadHost,
                host: store.setting.galleryHost
            )
            .tint(store.setting.accentColor)

        case .about:
            AboutView().tint(store.setting.accentColor)
        }
    }
}

// MARK: SettingRow
private struct SettingRow: View {
    private let rowType: SettingReducer.Route
    private let tapAction: (SettingReducer.Route) -> Void

    init(rowType: SettingReducer.Route, tapAction: @escaping (SettingReducer.Route) -> Void) {
        self.rowType = rowType
        self.tapAction = tapAction
    }

    var body: some View {
        Button {
            tapAction(rowType)
        } label: {
            HStack(spacing: 12) {
                Image(systemSymbol: rowType.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(rowType.tintColor, in: .rect(cornerRadius: 7))
                Text(rowType.value)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemSymbol: .chevronForward)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct SettingPageLayoutModifier: ViewModifier {
    func body(content: Content) -> some View {
        if DeviceUtil.isPad {
            content
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(uiColor: .systemGroupedBackground))
        } else {
            content
        }
    }
}

// MARK: Definition
extension SettingReducer.Route {
    var value: String {
        switch self {
        case .account:
            return L10n.Localizable.Enum.SettingStateRoute.Value.account
        case .general:
            return L10n.Localizable.Beta.browse
        case .appearance:
            return L10n.Localizable.Enum.SettingStateRoute.Value.appearance
        case .cache:
            return L10n.Localizable.Beta.downloads
        case .reading:
            return L10n.Localizable.Enum.SettingStateRoute.Value.reading
        case .statistics:
            return L10n.Localizable.Session.statistics
        case .laboratory:
            return L10n.Localizable.Beta.advanced
        case .privacy:
            return L10n.Localizable.Beta.privacy
        case .system:
            return L10n.Localizable.Beta.system
        case .about:
            return L10n.Localizable.Enum.SettingStateRoute.Value.about
        }
    }
    var symbol: SFSymbol {
        switch self {
        case .account:
            return .personFill
        case .general:
            return .switch2
        case .appearance:
            return .circleRighthalfFilled
        case .cache:
            return .squareAndArrowDown
        case .reading:
            return .newspaperFill
        case .statistics:
            return .chartBarFill
        case .laboratory:
            return .gearshape
        case .privacy:
            return .lockFill
        case .system:
            return .magnifyingglass
        case .about:
            return .pCircleFill
        }
    }
    var tintColor: Color {
        switch self {
        case .account:
            return .blue
        case .general:
            return .gray
        case .appearance:
            return .purple
        case .cache:
            return .cyan
        case .reading:
            return .orange
        case .statistics:
            return .mint
        case .laboratory:
            return .green
        case .privacy:
            return .red
        case .system:
            return .teal
        case .about:
            return .indigo
        }
    }
}

struct SettingView_Previews: PreviewProvider {
    static var previews: some View {
        SettingView(
            store: .init(initialState: .init(), reducer: SettingReducer.init),
            blurRadius: 0
        )
    }
}
