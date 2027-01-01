//
//  Misc.swift
//  EhPanda
//

import CasePaths
import Foundation
import SwiftyBeaver

typealias Logger = SwiftyBeaver
typealias FavoritesSortOrder = EhSetting.FavoritesSortOrder

protocol DateFormattable {
    var originalDate: Date { get }
}
extension DateFormattable {
    var formattedDateString: String {
        originalDate.formatted(
            Date.FormatStyle(
                date: .numeric,
                time: .shortened,
                locale: .autoupdatingCurrent,
                calendar: .autoupdatingCurrent,
                timeZone: .autoupdatingCurrent
            )
        )
    }
}

struct PageNumber: Equatable {
    var current = 0
    var maximum = 0
    var lastItemTimestamp: String?
    var nextGalleryID: String?
    var isNextButtonEnabled = false

    var isSinglePage: Bool {
        current == 0 && maximum == 0
    }
    func hasNextPage() -> Bool {
        current < maximum || isNextButtonEnabled
    }
    mutating func resetPages() {
        self = Self()
    }
}

struct GalleryCursorHistory: Equatable {
    private var visited = Set<String>()

    // Record only successful requests. A failed page must remain retryable.
    mutating func advance(from current: String?, to next: String?) -> Bool {
        guard let next, !next.isEmpty, next != current, !visited.contains(next) else { return false }
        if let current { visited.insert(current) }
        return true
    }
}

struct GalleryCursorPagination: Equatable {
    private(set) var revision = 0
    private(set) var page = PageNumber()
    private(set) var filter = Filter()
    private(set) var keyword = ""
    private(set) var nextID: String?
    private var cursors = GalleryCursorHistory()

    // Invalidate in-flight responses immediately. Only new criteria invalidate the displayed pages.
    mutating func beginRefresh(filter: Filter, keyword: String = "") -> Bool {
        if self.filter != filter || self.keyword != keyword {
            reset(filter: filter, keyword: keyword)
            return true
        }
        revision &+= 1
        return false
    }

    mutating func reset(filter: Filter, keyword: String = "") {
        revision &+= 1
        self.filter = filter
        self.keyword = keyword
        page.resetPages()
        resetCursors()
    }

    mutating func replace(with response: PageNumber, fallbackID: String?) {
        resetCursors()
        advance(to: response, fallbackID: fallbackID)
    }

    private mutating func resetCursors() {
        cursors = .init()
        nextID = nil
    }

    mutating func advance(to response: PageNumber, fallbackID: String?) {
        page = response
        let id = response.nextGalleryID ?? fallbackID
        guard response.hasNextPage(), cursors.advance(from: nextID, to: id) else {
            nextID = nil
            page.isNextButtonEnabled = false
            page.maximum = page.current
            return
        }
        nextID = id
    }
}

struct QuickSearchWord: Codable, Equatable, Identifiable {
    static var empty: Self { .init(name: "", content: "") }

    var id: UUID = .init()
    var name: String
    var content: String
}

@dynamicMemberLookup @CasePathable
enum LoadingState: Equatable, Hashable {
    case idle
    case loading
    case failed(AppError)
}
