//
//  Setting.swift
//  EhPanda
//

import SwiftUI
import Foundation
import ComposableArchitecture

enum AppNavigationItem: String, Codable, CaseIterable, Hashable, Identifiable {
    var id: String { rawValue }

    case home
    case search
    case popular
    case watched
    case history
    case favorites
    case cache
    case setting
    case more

    static let configurableItems: [Self] = [
        .home, .search, .popular, .watched, .history, .favorites, .cache
    ]

    static let defaultTabItems: [Self] = [.home, .search, .favorites, .cache]
}

struct Setting: Codable, Equatable {
    // Account
    var galleryHost: GalleryHost = .ehentai {
        didSet {
            if oldValue != galleryHost { visualUploadHost = nil }
        }
    }
    var showsNewDawnGreeting = false

    // General
    var enablesTagsExtension = false {
        didSet {
            if !enablesTagsExtension {
                translatesTags = false
                showsTagsSearchSuggestion = false
                showsImagesInTags = false
            }
        }
    }
    var translatesTags = false
    var showsTagsSearchSuggestion = false
    var showsImagesInTags = false
    var redirectsLinksToSelectedHost = false
    var detectsLinksFromClipboard = false
    var backgroundBlurRadius: Double = 10
    var autoLockPolicy: AutoLockPolicy = .never

    // System integration
    var enablesSystemContentSearch = false
    var displaysCoversInSystemSearch = false
    var enablesVisualSearch = false {
        didSet {
            if !enablesVisualSearch { visualUploadHost = nil }
        }
    }
    var visualUploadHost: GalleryHost?

    // Appearance
    var listDisplayMode: ListDisplayMode = .initial
    var preferredColorScheme = PreferredColorScheme.automatic
    var accentColor: Color = .blue
    var appIconType: AppIconType = .default
    var showsTagsInList = false
    var listTagsNumberMaximum = 0
    var displaysJapaneseTitle = true

    // Navigation
    var tabBarItems: [AppNavigationItem] = AppNavigationItem.defaultTabItems
    private var navigationLayoutVersion = 1

    // Cache
    var cacheImageQuality: CacheImageQuality = .standard
    var cacheConcurrentDownloads = 3
    var cacheAllowsCellularAccess = false
    var cacheResumesAutomatically = true

    // Reading
    var readingDirection: ReadingDirection = .vertical
    var prefetchLimit = 10
    var enablesLandscape = false
    var enablesDualPageMode = false
    var exceptCover = false
    var avoidsStatusBarInVerticalMode = true
    var contentDividerHeight: Double = 0
    var maximumScaleFactor: Double = 3
    var doubleTapScaleFactor: Double = 2
    var readerCrop: ReaderCrop = .off
    var readerPaper: ReaderBackdrop = .black
    var readerAwake: Bool = false
    var readerSmart: Bool = true
    var readerSingleBack: Bool = false
    var readerShift: Bool = false
    var readerMode: ReaderTextMode = .off
    var readerTarget: String = UserDefaults.standard.string(forKey: "readerTranslationLanguage") ?? ""
    var readerSwipe: Bool = UserDefaults.standard.object(forKey: "reader.swipeBook") as? Bool ?? true

    // Laboratory
    var bypassesSNIFiltering = false
}

struct SettingChange {
    static let didSave = Notification.Name("EhPanda.SettingChange.didSave")
    let before: Setting
    let after: Setting

    var affectsSystemSearch: Bool {
        before.enablesSystemContentSearch != after.enablesSystemContentSearch
            || before.displaysCoversInSystemSearch != after.displaysCoversInSystemSearch
    }

    // A scene can be editing a snapshot older than the one currently on disk.
    func applying(to current: Setting) -> Setting {
        if current == before { return after }
        var result = current
        func apply<Value: Equatable>(_ field: WritableKeyPath<Setting, Value>) {
            if before[keyPath: field] != after[keyPath: field] {
                result[keyPath: field] = after[keyPath: field]
            }
        }
        apply(\.galleryHost)
        apply(\.showsNewDawnGreeting)
        apply(\.enablesTagsExtension)
        apply(\.translatesTags)
        apply(\.showsTagsSearchSuggestion)
        apply(\.showsImagesInTags)
        apply(\.redirectsLinksToSelectedHost)
        apply(\.detectsLinksFromClipboard)
        apply(\.backgroundBlurRadius)
        apply(\.autoLockPolicy)
        apply(\.enablesSystemContentSearch)
        apply(\.displaysCoversInSystemSearch)
        apply(\.enablesVisualSearch)
        apply(\.visualUploadHost)
        if !result.enablesVisualSearch || result.visualUploadHost != result.galleryHost {
            result.visualUploadHost = nil
        }
        apply(\.listDisplayMode)
        apply(\.preferredColorScheme)
        apply(\.accentColor)
        apply(\.appIconType)
        apply(\.showsTagsInList)
        apply(\.listTagsNumberMaximum)
        apply(\.displaysJapaneseTitle)
        apply(\.tabBarItems)
        apply(\.cacheImageQuality)
        apply(\.cacheConcurrentDownloads)
        apply(\.cacheAllowsCellularAccess)
        apply(\.cacheResumesAutomatically)
        apply(\.readingDirection)
        apply(\.prefetchLimit)
        apply(\.enablesLandscape)
        apply(\.enablesDualPageMode)
        apply(\.exceptCover)
        apply(\.avoidsStatusBarInVerticalMode)
        apply(\.contentDividerHeight)
        apply(\.maximumScaleFactor)
        apply(\.doubleTapScaleFactor)
        apply(\.readerCrop)
        apply(\.readerPaper)
        apply(\.readerAwake)
        apply(\.readerSmart)
        apply(\.readerSingleBack)
        apply(\.readerShift)
        apply(\.readerMode)
        apply(\.readerTarget)
        apply(\.readerSwipe)
        apply(\.bypassesSNIFiltering)
        return result
    }
}

enum GalleryHost: String, Codable, Equatable, CaseIterable, Identifiable {
    case ehentai = "E-Hentai"
    case exhentai = "ExHentai"

    var id: Int { hashValue }
    var url: URL {
        switch self {
        case .ehentai:
            return Defaults.URL.ehentai
        case .exhentai:
            return Defaults.URL.exhentai
        }
    }
    var cookieURLs: [URL] {
        switch self {
        case .ehentai:
            return [Defaults.URL.ehentai]

        case .exhentai:
            return [Defaults.URL.exhentai, Defaults.URL.sexhentai]
        }
    }
    var abbr: String {
        switch self {
        case .ehentai:
            return "eh"
        case .exhentai:
            return "ex"
        }
    }
}

enum AutoLockPolicy: Int, Codable, CaseIterable, Identifiable {
    var id: Int { rawValue }

    case never = -1
    case instantly = 0
    case sec15 = 15
    case min1 = 60
    case min5 = 300
    case min10 = 600
    case min30 = 1800
}

extension AutoLockPolicy {
    var value: String {
        switch self {
        case .never:
            return L10n.Localizable.Enum.AutoLockPolicy.Value.never
        case .instantly:
            return L10n.Localizable.Enum.AutoLockPolicy.Value.instantly
        case .sec15:
            return L10n.Localizable.Common.Value.seconds("\(rawValue)")
        case .min1:
            return L10n.Localizable.Common.Value.minute("\(rawValue / 60)")
        case .min5, .min10, .min30:
            return L10n.Localizable.Common.Value.minutes("\(rawValue / 60)")
        }
    }
}

enum PreferredColorScheme: Int, Codable, CaseIterable, Identifiable {
    var id: Int { rawValue }

    case automatic
    case light
    case dark
}
extension PreferredColorScheme {
    var value: String {
        switch self {
        case .automatic:
            return L10n.Localizable.Enum.PreferredColorScheme.Value.automatic
        case .light:
            return L10n.Localizable.Enum.PreferredColorScheme.Value.light
        case .dark:
            return L10n.Localizable.Enum.PreferredColorScheme.Value.dark
        }
    }
    var userInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .automatic:
            return .unspecified
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

enum ReadingDirection: Int, Codable, CaseIterable, Identifiable {
    var id: Int { rawValue }

    case vertical
    case rightToLeft
    case leftToRight
}
extension ReadingDirection {
    var value: String {
        switch self {
        case .vertical:
            return L10n.Localizable.Enum.ReadingDirection.Value.vertical
        case .rightToLeft:
            return L10n.Localizable.Enum.ReadingDirection.Value.rightToLeft
        case .leftToRight:
            return L10n.Localizable.Enum.ReadingDirection.Value.leftToRight
        }
    }
}

enum ListDisplayMode: Int, Codable, CaseIterable, Identifiable {
    var id: Int { rawValue }

    case detail
    case waterfall
    case covers
}
extension ListDisplayMode {
    static var initial: Self {
        var mode: Self = .detail
        AppUtil.dispatchMainSync {
            if DeviceUtil.isPadWidth { mode = .waterfall }
        }
        return mode
    }

    var value: String {
        switch self {
        case .detail:
            return L10n.Localizable.Enum.ListDisplayMode.Value.detail
        case .waterfall:
            return L10n.Localizable.Enum.ListDisplayMode.Value.waterfall
        case .covers:
            return L10n.Localizable.Books.covers
        }
    }
}

extension Setting {
    static let maximumConfigurableTabCount = 4

    var phoneTabItems: [AppNavigationItem] { tabBarItems + [.more] }

    var availableTabItems: [AppNavigationItem] {
        AppNavigationItem.configurableItems.filter { !tabBarItems.contains($0) }
    }

    mutating func normalizeNavigationItems() {
        var seen = Set<AppNavigationItem>()
        tabBarItems = Array(tabBarItems.filter {
            AppNavigationItem.configurableItems.contains($0) && seen.insert($0).inserted
        }.prefix(Self.maximumConfigurableTabCount))
    }

    @discardableResult
    mutating func addNavigationItem(
        _ item: AppNavigationItem,
        replacing replacedItem: AppNavigationItem? = nil
    ) -> Bool {
        guard availableTabItems.contains(item) else { return false }
        if let replacedItem {
            guard let index = tabBarItems.firstIndex(of: replacedItem) else { return false }
            tabBarItems[index] = item
        } else {
            guard tabBarItems.count < Self.maximumConfigurableTabCount else { return false }
            tabBarItems.append(item)
        }
        return true
    }
}

// swiftlint:disable line_length
// MARK: Manually decode
extension Setting {
    init(from decoder: Decoder) {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        // Account
        galleryHost = (try? container?.decodeIfPresent(GalleryHost.self, forKey: .galleryHost)) ?? .ehentai
        showsNewDawnGreeting = (try? container?.decodeIfPresent(Bool.self, forKey: .showsNewDawnGreeting)) ?? false
        // General
        enablesTagsExtension = (try? container?.decodeIfPresent(Bool.self, forKey: .enablesTagsExtension)) ?? false
        translatesTags = (try? container?.decodeIfPresent(Bool.self, forKey: .translatesTags)) ?? false
        showsTagsSearchSuggestion = (try? container?.decodeIfPresent(Bool.self, forKey: .showsTagsSearchSuggestion)) ?? false
        showsImagesInTags = (try? container?.decodeIfPresent(Bool.self, forKey: .showsImagesInTags)) ?? false
        redirectsLinksToSelectedHost = (try? container?.decodeIfPresent(Bool.self, forKey: .redirectsLinksToSelectedHost)) ?? false
        detectsLinksFromClipboard = (try? container?.decodeIfPresent(Bool.self, forKey: .detectsLinksFromClipboard)) ?? false
        backgroundBlurRadius = (try? container?.decodeIfPresent(Double.self, forKey: .backgroundBlurRadius)) ?? 10
        autoLockPolicy = (try? container?.decodeIfPresent(AutoLockPolicy.self, forKey: .autoLockPolicy)) ?? .never
        // System integration
        enablesSystemContentSearch = (try? container?.decodeIfPresent(
            Bool.self, forKey: .enablesSystemContentSearch
        )) ?? false
        displaysCoversInSystemSearch = (try? container?.decodeIfPresent(
            Bool.self, forKey: .displaysCoversInSystemSearch
        )) ?? false
        enablesVisualSearch = (try? container?.decodeIfPresent(
            Bool.self, forKey: .enablesVisualSearch
        )) ?? false
        if enablesVisualSearch,
           let host = try? container?.decode(GalleryHost.self, forKey: .visualUploadHost),
           host == galleryHost {
            visualUploadHost = host
        }
        // Appearance
        if let savedMode = try? container?.decodeIfPresent(ListDisplayMode.self, forKey: .listDisplayMode) {
            listDisplayMode = savedMode
        }
        preferredColorScheme = (try? container?.decodeIfPresent(PreferredColorScheme.self, forKey: .preferredColorScheme)) ?? .automatic
        accentColor = (try? container?.decodeIfPresent(Color.self, forKey: .accentColor)) ?? .blue
        appIconType = (try? container?.decodeIfPresent(AppIconType.self, forKey: .appIconType)) ?? .default
        showsTagsInList = (try? container?.decodeIfPresent(Bool.self, forKey: .showsTagsInList)) ?? false
        listTagsNumberMaximum = (try? container?.decodeIfPresent(Int.self, forKey: .listTagsNumberMaximum)) ?? 0
        displaysJapaneseTitle = (try? container?.decodeIfPresent(Bool.self, forKey: .displaysJapaneseTitle)) ?? true
        // Navigation
        let savedTabs = try? container?.decodeIfPresent([AppNavigationItem].self, forKey: .tabBarItems)
        let savedLayoutVersion = try? container?.decodeIfPresent(Int.self, forKey: .navigationLayoutVersion)
        if savedLayoutVersion == nil, let savedTabs, savedTabs != [.search] {
            // Legacy layouts had an implicit, fixed Home tab.
            tabBarItems = [.home] + savedTabs
        } else {
            tabBarItems = savedTabs == [.search] && savedLayoutVersion == nil
                ? AppNavigationItem.defaultTabItems
                : savedTabs ?? AppNavigationItem.defaultTabItems
        }
        normalizeNavigationItems()
        // Cache
        cacheImageQuality = (try? container?.decodeIfPresent(CacheImageQuality.self, forKey: .cacheImageQuality)) ?? .standard
        cacheConcurrentDownloads = (try? container?.decodeIfPresent(Int.self, forKey: .cacheConcurrentDownloads)) ?? 3
        cacheAllowsCellularAccess = (try? container?.decodeIfPresent(Bool.self, forKey: .cacheAllowsCellularAccess)) ?? false
        cacheResumesAutomatically = (try? container?.decodeIfPresent(Bool.self, forKey: .cacheResumesAutomatically)) ?? true
        // Reading
        readingDirection = (try? container?.decodeIfPresent(ReadingDirection.self, forKey: .readingDirection)) ?? .vertical
        prefetchLimit = (try? container?.decodeIfPresent(Int.self, forKey: .prefetchLimit)) ?? 10
        enablesLandscape = (try? container?.decodeIfPresent(Bool.self, forKey: .enablesLandscape)) ?? false
        enablesDualPageMode = (try? container?.decodeIfPresent(Bool.self, forKey: .enablesDualPageMode)) ?? false
        exceptCover = (try? container?.decodeIfPresent(Bool.self, forKey: .exceptCover)) ?? false
        avoidsStatusBarInVerticalMode = (try? container?.decodeIfPresent(
            Bool.self, forKey: .avoidsStatusBarInVerticalMode
        )) ?? true
        contentDividerHeight = (try? container?.decodeIfPresent(Double.self, forKey: .contentDividerHeight)) ?? 0
        maximumScaleFactor = (try? container?.decodeIfPresent(Double.self, forKey: .maximumScaleFactor)) ?? 3
        doubleTapScaleFactor = (try? container?.decodeIfPresent(Double.self, forKey: .doubleTapScaleFactor)) ?? 2
        readerCrop = (try? container?.decodeIfPresent(ReaderCrop.self, forKey: .readerCrop)) ?? readerCrop
        readerPaper = (try? container?.decodeIfPresent(ReaderBackdrop.self, forKey: .readerPaper)) ?? readerPaper
        readerAwake = (try? container?.decodeIfPresent(Bool.self, forKey: .readerAwake)) ?? readerAwake
        readerSmart = (try? container?.decodeIfPresent(Bool.self, forKey: .readerSmart)) ?? readerSmart
        readerSingleBack = (try? container?.decodeIfPresent(Bool.self, forKey: .readerSingleBack)) ?? readerSingleBack
        readerShift = (try? container?.decodeIfPresent(Bool.self, forKey: .readerShift)) ?? readerShift
        readerMode = (try? container?.decodeIfPresent(ReaderTextMode.self, forKey: .readerMode)) ?? readerMode
        readerTarget = (try? container?.decodeIfPresent(String.self, forKey: .readerTarget)) ?? readerTarget
        readerSwipe = (try? container?.decodeIfPresent(Bool.self, forKey: .readerSwipe)) ?? readerSwipe
        // Laboratory
        bypassesSNIFiltering = (try? container?.decodeIfPresent(Bool.self, forKey: .bypassesSNIFiltering)) ?? false
    }
}
// swiftlint:enable line_length
