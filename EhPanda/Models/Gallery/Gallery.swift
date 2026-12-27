//
//  Gallery.swift
//  EhPanda
//

import SwiftUI
import os

// Library queries often need only the cover, title and page count. Keep the
// database bytes until the first tag consumer, without retaining a managed object.
@propertyWrapper
struct GalleryTags: Codable, Equatable {
    private enum Storage {
        case encoded(Data)
        case decoded([GalleryTag])
    }

    // Regular galleries keep the array inline. Only a database snapshot has
    // shared state, and assigning a replacement detaches from it immediately.
    private enum Source {
        case ready([GalleryTag])
        case pending(OSAllocatedUnfairLock<Storage>)
    }
    private var source: Source

    init(wrappedValue: [GalleryTag]) { source = .ready(wrappedValue) }

    init(databaseData: Data) {
        source = .pending(OSAllocatedUnfairLock(initialState: .encoded(databaseData)))
    }

    var isDatabaseSnapshot: Bool {
        if case .pending = source { return true }
        return false
    }

    // Diffing a grid must not decode every offscreen gallery. Inspect snapshots
    // one at a time: the two values can share the same non-recursive lock.
    static func == (lhs: Self, rhs: Self) -> Bool {
        if case .pending(let left) = lhs.source, case .pending(let right) = rhs.source,
           case .encoded(let first) = left.withLock({ $0 }),
           case .encoded(let second) = right.withLock({ $0 }),
           first == second { return true }
        return lhs.wrappedValue == rhs.wrappedValue
    }

    var wrappedValue: [GalleryTag] {
        get {
            switch source {
            case .ready(let tags): return tags
            case .pending(let cache):
                return cache.withLock { state in
                    switch state {
                    case .decoded(let tags): return tags
                    case .encoded(let data):
                        let tags: [GalleryTag] = data.toObject() ?? []
                        state = .decoded(tags)
                        return tags
                    }
                }
            }
        }
        set { source = .ready(newValue) }
    }

    init(from decoder: Decoder) throws {
        source = .ready(try [GalleryTag](from: decoder))
    }

    func encode(to encoder: Encoder) throws {
        try wrappedValue.encode(to: encoder)
    }
}

struct Gallery: Identifiable, Codable, Equatable, Hashable {
    static func == (lhs: Gallery, rhs: Gallery) -> Bool {
        lhs.gid == rhs.gid
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(gid)
    }

    // Navigation equality is identity-only. Rendering and disk snapshots need
    // to notice edits to an existing gallery as well.
    func hasSameContent(as other: Gallery) -> Bool {
        gid == other.gid
            && title == other.title
            && rating == other.rating
            && category == other.category
            && uploader == other.uploader
            && pageCount == other.pageCount
            && postedDate == other.postedDate
            && coverURL == other.coverURL
            && galleryURL == other.galleryURL
            && token == other.token
            && lastOpenDate == other.lastOpenDate
            && tagSnapshot == other.tagSnapshot
    }

    static var empty: Gallery {
        .init(
            gid: UUID().uuidString,
            token: "",
            title: "",
            rating: 0.0,
            tags: [],
            category: .doujinshi,
            uploader: "",
            pageCount: 1,
            postedDate: .now,
            coverURL: nil,
            galleryURL: nil
        )
    }
    static let preview = Gallery(
        gid: UUID().uuidString,
        token: "",
        title: "Preview",
        rating: 3.5,
        tags: [],
        category: .doujinshi,
        uploader: "Anonymous",
        pageCount: 1,
        postedDate: .now,
        coverURL: URL(
            string: "https://github.com/"
            + "EhPanda-Team/Imageset/blob/"
            + "main/JPGs/2.jpg?raw=true"
        ),
        galleryURL: nil
    )

    var trimmedTitle: String {
        var title = title
        if let range = title.range(of: "|") {
            title = String(title[..<range.lowerBound])
        }
        title = title.barcesAndSpacesRemoved
        return title
    }
    var language: Language? {
        let rawValue = tags
            .first(where: { $0.namespace == .language })?.contents
            .first(where: { Language(rawValue: $0.firstLetterCapitalizedText) != nil })
            .map(\.firstLetterCapitalizedText) ?? ""
        return .init(rawValue: rawValue)
    }
    func tagContents(maximum: Int) -> [GalleryTag.Content] {
        if tags.count == 1, maximum <= 0 || maximum >= tags[0].contents.count {
            return tags[0].contents
        }
        guard maximum > 0 else { return tags.flatMap(\.contents) }
        var result = [GalleryTag.Content]()
        for tag in tags {
            result.append(contentsOf: tag.contents.prefix(maximum - result.count))
            if result.count == maximum { break }
        }
        return result
    }

    var id: String { gid }
    let gid: String
    let token: String

    var title: String
    var rating: Float
    @GalleryTags var tags: [GalleryTag]
    var tagSnapshot: GalleryTags { _tags }
    let category: Category
    var uploader: String?
    var pageCount: Int
    let postedDate: Date
    let coverURL: URL?
    let galleryURL: URL?
    var lastOpenDate: Date?

    mutating func loadTagsOnDemand(from data: Data) {
        _tags = GalleryTags(databaseData: data)
    }
}

extension Array where Element == Gallery {
    mutating func appendUniqueGalleries(_ galleries: [Gallery]) {
        var existingIDs = Set(map(\.id))
        append(contentsOf: galleries.filter { existingIDs.insert($0.id).inserted })
    }
}

extension Gallery: DateFormattable, CustomStringConvertible {
    var description: String {
        "Gallery(\(gid))"
    }

    var color: Color {
        category.color
    }
    var originalDate: Date {
        postedDate
    }
}
