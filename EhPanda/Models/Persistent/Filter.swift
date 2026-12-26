//
//  Filter.swift
//  EhPanda
//

import Foundation

struct Filter: Codable, Hashable {
    static let categories = Set(Category.allFiltersCases)

    var included = categories
    var minimumRating: Int?
    var lower = ""
    var upper = ""
    var options = Set<Option>()

    enum Option: String, CaseIterable, Hashable, Codable {
        case onlyWithTorrents, expungedGalleries, disableLanguage, disableUploader, disableTags
    }

    var excludedMask: Int {
        Self.categories.subtracting(included).reduce(0) { $0 | $1.filterValue }
    }

    var hasPages: Bool { !lower.isEmpty || !upper.isEmpty }
    var isActive: Bool { included != Self.categories || hasAdvanced }
    var hasAdvanced: Bool { minimumRating != nil || hasPages || !options.isEmpty }

    var validPages: Bool {
        let minPages = Int(lower) ?? 0
        let maxPages = Int(upper) ?? 0
        return (lower.isEmpty || minPages > 0) && (upper.isEmpty || maxPages > 0)
            && (upper.isEmpty || minPages <= maxPages)
    }

    // Narrow ranges are valid for a local list but can produce no results online.
    var narrowRange: Bool {
        let minPages = Int(lower) ?? 0
        if minPages > 1000 { return true }
        guard let maxPages = Int(upper) else { return false }
        return maxPages < 10 || (minPages > 0 && (maxPages - minPages < 20 || Double(minPages) > Double(maxPages) * 0.8))
    }

    var isValid: Bool {
        !included.isEmpty && validPages && (minimumRating.map { (2...5).contains($0) } ?? true)
    }

    var forPopular: Self {
        var copy = self
        copy.options = []
        return copy
    }

    func includes(_ gallery: Gallery) -> Bool {
        (included == Self.categories || included.contains(gallery.category))
            && gallery.rating >= Float(minimumRating ?? 0)
            && gallery.pageCount >= (Int(lower) ?? 0)
            && gallery.pageCount <= (Int(upper) ?? Int.max)
    }

    // Keep the pre-3.0 keys so defaults and saved searches can be shared with older builds.
    private enum Key: String, CodingKey {
        case doujinshi, manga, artistCG, gameCG, western, nonH, imageSet, cosplay, asianPorn, misc
        case advanced, galleryName, galleryTags, minRatingActivated, minRating
        case pageRangeActivated, pageLowerBound, pageUpperBound
        case onlyWithTorrents, expungedGalleries, disableLanguage, disableUploader, disableTags
    }

    private static let categoryKeys: [Category: Key] = [
        .doujinshi: .doujinshi, .manga: .manga, .artistCG: .artistCG, .gameCG: .gameCG, .western: .western,
        .nonH: .nonH, .imageSet: .imageSet, .cosplay: .cosplay, .asianPorn: .asianPorn, .misc: .misc
    ]

    init() {}

    init(from decoder: Decoder) throws {
        guard let data = try? decoder.container(keyedBy: Key.self) else { return }
        func enabled(_ key: Key) -> Bool { (try? data.decode(Bool.self, forKey: key)) == true }
        for (category, key) in Self.categoryKeys where enabled(key) { included.remove(category) }
        // Previously both 0 and 1023 meant no category constraint.
        if included.isEmpty { included = Self.categories }
        guard enabled(.advanced) else { return }
        if enabled(.minRatingActivated), let value = try? data.decode(Int.self, forKey: .minRating),
           (2...5).contains(value) {
            minimumRating = value
        }
        if enabled(.pageRangeActivated) {
            lower = (try? data.decode(String.self, forKey: .pageLowerBound)) ?? ""
            upper = (try? data.decode(String.self, forKey: .pageUpperBound)) ?? ""
            if Int(lower) == nil { lower = "" }
            if Int(upper) == nil { upper = "" }
            if !validPages { lower = ""; upper = "" }
        }
        for option in Option.allCases {
            if let key = Key(rawValue: option.rawValue), enabled(key) { options.insert(option) }
        }
    }

    func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: Key.self)
        for (category, key) in Self.categoryKeys {
            try data.encode(!included.contains(category), forKey: key)
        }
        try data.encode(hasAdvanced, forKey: .advanced)
        try data.encode(true, forKey: .galleryName)
        try data.encode(true, forKey: .galleryTags)
        try data.encode(minimumRating != nil, forKey: .minRatingActivated)
        try data.encodeIfPresent(minimumRating, forKey: .minRating)
        try data.encode(hasPages, forKey: .pageRangeActivated)
        try data.encode(lower, forKey: .pageLowerBound)
        try data.encode(upper, forKey: .pageUpperBound)
        for option in Option.allCases {
            if let key = Key(rawValue: option.rawValue) {
                try data.encode(options.contains(option), forKey: key)
            }
        }
    }
}

struct GalleryQueryID: Hashable {
    let keyword: String
    let filter: Filter
    var sort: GallerySearchOrder = .site
}
