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

struct GalleryCursorPagination: Equatable {
    private(set) var revision = 0
    private(set) var page = PageNumber()
    private(set) var filter = Filter()
    private(set) var keyword = ""
    private(set) var nextID: String?
    private var visited = Set<String>()

    mutating func reset(filter: Filter, keyword: String = "") {
        revision &+= 1
        self.filter = filter
        self.keyword = keyword
        visited.removeAll()
        page.resetPages()
        nextID = nil
    }

    mutating func advance(to response: PageNumber, fallbackID: String?) {
        if let nextID { visited.insert(nextID) }
        page = response
        guard response.hasNextPage(), let id = response.nextGalleryID ?? fallbackID,
              !id.isEmpty, !visited.contains(id) else {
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
