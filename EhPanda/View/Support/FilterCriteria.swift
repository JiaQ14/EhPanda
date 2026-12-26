//
//  FilterCriteria.swift
//  EhPanda
//

import Foundation

struct DefaultFilterChange {
    let range: FilterRange
    let filter: Filter
}

enum FilterRange: CaseIterable, Identifiable {
    case search, frontpage, popular, watched

    static let didChange = Notification.Name("EhPanda.defaultFilterChanged")
    private static let popularKey = "filters.popular.v1"

    static func popularDefault(in defaults: UserDefaults = .standard) -> Filter? {
        let filter: Filter? = defaults.data(forKey: popularKey)?.toObject()
        return filter?.forPopular
    }

    static func savePopular(_ value: Filter, in defaults: UserDefaults = .standard) {
        defaults.set(value.forPopular.toData(), forKey: popularKey)
    }

    // Before Beta 5, Popular and Frontpage shared one default.
    static func preservePopular(_ previous: Filter, in defaults: UserDefaults = .standard) {
        if popularDefault(in: defaults) == nil { savePopular(previous, in: defaults) }
    }

    var id: Self { self }
    var title: String {
        switch self {
        case .search: L10n.Localizable.SearchView.Title.search
        case .frontpage: L10n.Localizable.FrontpageView.Title.frontpage
        case .popular: L10n.Localizable.PopularView.Title.popular
        case .watched: L10n.Localizable.WatchedView.Title.watched
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .frontpage: "newspaper"
        case .popular: "flame"
        case .watched: "tag"
        }
    }
}

extension Filter.Option {
    var title: String {
        typealias Title = L10n.Localizable.FiltersView.Title
        switch self {
        case .onlyWithTorrents: return Title.onlyShowGalleriesWithTorrents
        case .expungedGalleries: return Title.searchExpungedGalleries
        case .disableLanguage: return Title.disableLanguageFilter
        case .disableUploader: return Title.disableUploaderFilter
        case .disableTags: return Title.disableTagsFilter
        }
    }
}

extension Filter {
    enum Criterion: Hashable {
        case categories, rating, pages, option(Option)
    }

    var criteria: [Criterion] {
        var result = [Criterion]()
        if included != Self.categories { result.append(.categories) }
        if minimumRating != nil { result.append(.rating) }
        if hasPages { result.append(.pages) }
        return result + Option.allCases.filter(options.contains).map(Criterion.option)
    }

    mutating func toggle(_ category: Category) {
        guard Self.categories.contains(category) else { return }
        if included == Self.categories {
            included = [category]
        } else if included.contains(category) {
            included.remove(category)
            if included.isEmpty { included = Self.categories }
        } else {
            included.insert(category)
        }
    }

    mutating func remove(_ criterion: Criterion) {
        switch criterion {
        case .categories: included = Self.categories
        case .rating: minimumRating = nil
        case .pages:
            lower = ""
            upper = ""
        case .option(let option): options.remove(option)
        }
    }

    func title(for criterion: Criterion) -> String {
        switch criterion {
        case .categories:
            let excluded = Category.allFiltersCases.filter { !included.contains($0) }
            if excluded.count < included.count {
                return L10n.Localizable.Refine.exclude(excluded.map(\.value).joined(separator: " / "))
            }
            return Category.allFiltersCases.filter(included.contains).map(\.value).joined(separator: " / ")
        case .rating:
            return "≥ \(minimumRating ?? 0) ★"
        case .pages:
            let bounds = upper.isEmpty ? "≥ " + lower : lower.isEmpty ? "≤ " + upper : lower + "–" + upper
            return L10n.Localizable.Common.Value.pages(bounds)
        case .option(let option): return option.title
        }
    }

    var summary: String { criteria.map(title(for:)).joined(separator: " · ") }

    var normalized: Self {
        var copy = self
        if let value = Int(lower) { copy.lower = String(value) }
        if let value = Int(upper) { copy.upper = String(value) }
        return copy
    }
}
