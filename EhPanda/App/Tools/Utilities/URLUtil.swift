//
//  URLUtil.swift
//  EhPanda
//

import Foundation

struct URLUtil {
    // Fetch
    static func searchList(keyword: String, filter: Filter) -> URL {
        if keyword.isEmpty { return frontpageList(filter: filter) }
        return Defaults.URL.host.appending(queryItems: [.fSearch: keyword]).applyingFilter(filter)
    }

    static func moreSearchList(keyword: String, filter: Filter, lastID: String) -> URL {
        if keyword.isEmpty { return moreFrontpageList(filter: filter, lastID: lastID) }
        return Defaults.URL.host.appending(queryItems: [.fSearch: keyword, .next: lastID]).applyingFilter(filter)
    }

    static func frontpageList(filter: Filter) -> URL {
        Defaults.URL.host.applyingFilter(filter)
    }

    static func moreFrontpageList(filter: Filter, lastID: String) -> URL {
        Defaults.URL.host.appending(queryItems: [.next: lastID]).applyingFilter(filter)
    }

    static func popularList(filter: Filter) -> URL {
        Defaults.URL.popular.applyingFilter(filter, categoriesOnly: true)
    }

    static func watchedList(filter: Filter, keyword: String = "") -> URL {
        var url = Defaults.URL.watched
        if !keyword.isEmpty {
            url.append(queryItems: [.fSearch: keyword])
        }
        return url.applyingFilter(filter)
    }

    static func moreWatchedList(filter: Filter, lastID: String, keyword: String = "") -> URL {
        var url = Defaults.URL.watched.appending(queryItems: [.next: lastID])
        if !keyword.isEmpty {
            url.append(queryItems: [.fSearch: keyword])
        }
        return url.applyingFilter(filter)
    }

    static func favoritesList(
        favIndex: Int,
        keyword: String = "",
        sortOrder: FavoritesSortOrder? = nil
    ) -> URL {
        var url = Defaults.URL.favorites
        if favIndex != -1 {
            url.append(queryItems: [.favcat: String(favIndex)])
        } else {
            url.append(queryItems: [.favcat: .all])
        }
        if !keyword.isEmpty {
            url.append(queryItems: [.fSearch: keyword])
            url.append(queryItems: [.sn: .filterOn, .st: .filterOn, .sf: .filterOn])
        }
        if let sortOrder = sortOrder {
            url.append(queryItems: [
                .inlineSet: sortOrder == .favoritedTime
                ? .sortOrderByFavoritedTime : .sortOrderByUpdateTime
            ])
        }
        return url
    }

    static func moreFavoritesList(
        favIndex: Int,
        lastID: String,
        lastTimestamp: String,
        keyword: String = ""
    ) -> URL {
        var url = Defaults.URL.favorites.appending(queryItems: [.next: [lastID, lastTimestamp].joined(separator: "-")])
        if favIndex != -1 {
            url.append(queryItems: [.favcat: String(favIndex)])
        } else {
            url.append(queryItems: [.favcat: .all])
        }
        if !keyword.isEmpty {
            url.append(queryItems: [.fSearch: keyword])
            url.append(queryItems: [.sn: .filterOn, .st: .filterOn, .sf: .filterOn])
        }
        return url
    }

    static func toplistsList(catIndex: Int, pageNum: Int? = nil) -> URL {
        var url = Defaults.URL.toplist.appending(queryItems: [.topcat: String(catIndex)])
        if let pageNum = pageNum {
            url.append(queryItems: [.letterP: String(pageNum)])
        }
        return url
    }

    static func moreToplistsList(catIndex: Int, pageNum: Int) -> URL {
        Defaults.URL.toplist.appending(queryItems: [.topcat: String(catIndex), .letterP: String(pageNum)])
    }

    static func galleryDetail(url: URL) -> URL {
        url.appending(queryItems: [.showComments: .one])
    }

    static func galleryTorrents(gid: String, token: String) -> URL {
        Defaults.URL.galleryTorrents.appending(queryItems: [.gid: gid, .token: token])
    }

    // Account Associated Operations
    static func addFavorite(gid: String, token: String) -> URL {
        Defaults.URL.galleryPopups
            .appending(queryItems: [.gid: gid, .token: token])
            .appending(queryItems: [.act: .addFavAct])
    }

    static func userInfo(uid: String) -> URL {
        Defaults.URL.forum.appending(queryItems: [.showUser: uid])
    }

    // Misc
    static func detailPage(url: URL, pageNum: Int) -> URL {
        url.appending(queryItems: [.letterP: String(pageNum)])
    }

    static func combinedPreviewURL(plainURL: URL, width: String, height: String, offset: String) -> URL {
        plainURL.appending(queryItems: [.ehpandaWidth: width, .ehpandaHeight: height, .ehpandaOffset: offset])
    }

    // GitHub
    static func githubAPI(repoName: String) -> URL {
        Defaults.URL.githubAPI.appendingPathComponent("\(repoName)/releases/latest")
    }

    static func githubDownload(repoName: String, fileName: String) -> URL {
        Defaults.URL.github.appendingPathComponent("\(repoName)/releases/latest/download/\(fileName)")
    }
}

// MARK: Combining (Filter)
private extension URL {
    func applyingFilter(_ filter: Filter, categoriesOnly: Bool = false) -> URL {
        var items = [Defaults.URL.Component.Key: String]()
        let mask = filter.excludedMask
        if mask != 0, mask != 1023 { items[.fCats] = String(mask) }
        guard !categoriesOnly, filter.hasAdvanced else { return appending(queryItems: items) }

        items[.advSearch] = "1"
        if let rating = filter.minimumRating, (2...5).contains(rating) { items[.fSrdd] = String(rating) }
        if filter.validPages {
            if !filter.lower.isEmpty { items[.fSpf] = filter.lower }
            if !filter.upper.isEmpty { items[.fSpt] = filter.upper }
        }
        for option in filter.options {
            let key: Defaults.URL.Component.Key = switch option {
            case .onlyWithTorrents: .fSto
            case .expungedGalleries: .fSh
            case .disableLanguage: .fSfl
            case .disableUploader: .fSfu
            case .disableTags: .fSft
            }
            items[key] = Defaults.URL.Component.Value.filterOn.rawValue
        }
        return appending(queryItems: items)
    }
}
