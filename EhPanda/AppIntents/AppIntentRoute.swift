//
//  AppIntentRoute.swift
//  EhPanda
//

import Foundation

// Capture the same site and permissions for the picker, request and results.
struct VisualSearchScope: Codable, Hashable, Sendable {
    enum Mode: String, Codable, Sendable {
        case online, disabled, privateBrowsing
    }

    let site: GalleryHost
    let mode: Mode

    init(site: GalleryHost, allowedSite: GalleryHost?, isPrivate: Bool) {
        self.site = site
        if isPrivate {
            mode = .privateBrowsing
        } else {
            mode = allowedSite == site ? .online : .disabled
        }
    }

    var uploadHost: GalleryHost? { mode == .online ? site : nil }
}

struct VisualSearchResults: Codable, Hashable, Sendable, CustomStringConvertible {
    let ids: [String]
    let query: String
    let scope: VisualSearchScope
    var onlineFailed = false
    var indexing = false

    var description: String { "VisualSearchResults(count: \(ids.count))" }
}

enum AppIntentRoute: Codable, Equatable, Sendable {
    case section(AppIntentSection)
    case search(String)
    case visual(VisualSearchResults)
    case gallery(gid: String, readingProgress: Int?)
}

enum AppIntentPreferences {
    private static let visualSearchKey = "appIntent.enablesVisualSearch"
    private static let uploadKey = "appIntent.visualUploadHost"

    static var enablesVisualSearch: Bool {
        UserDefaults.standard.bool(forKey: visualSearchKey)
    }

    static var visualSearchScope: VisualSearchScope {
        let allowed = UserDefaults.standard.string(forKey: uploadKey).flatMap(GalleryHost.init(rawValue:))
        return VisualSearchScope(
            site: AppUtil.galleryHost, allowedSite: enablesVisualSearch ? allowed : nil,
            isPrivate: BrowsingSession.recordingID == nil
        )
    }

    static var uploadHost: GalleryHost? { visualSearchScope.uploadHost }

    static func update(using setting: Setting) {
        let host = setting.enablesVisualSearch && setting.visualUploadHost == setting.galleryHost
            ? setting.visualUploadHost : nil
        UserDefaults.standard.set(host?.rawValue, forKey: uploadKey)
        UserDefaults.standard.set(setting.enablesVisualSearch, forKey: visualSearchKey)
    }
}

final class AppIntentNavigationStore: @unchecked Sendable {
    static let shared = AppIntentNavigationStore()
    static let didEnqueueNotification = Notification.Name(
        "app.ehpanda.app-intent-navigation-requested"
    )

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key = "appIntent.pendingNavigationRoute"
    private var pendingVisual: VisualSearchResults?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func enqueue(_ route: AppIntentRoute) {
        lock.withLock {
            // Visual searches execute in the foreground. Never persist OCR text.
            if case .visual(let results) = route {
                pendingVisual = results
                defaults.removeObject(forKey: key)
            } else if let data = try? JSONEncoder().encode(route) {
                pendingVisual = nil
                defaults.set(data, forKey: key)
            }
        }
        NotificationCenter.default.post(name: Self.didEnqueueNotification, object: nil)
    }

    func consume() -> AppIntentRoute? {
        lock.withLock {
            if let pendingVisual {
                self.pendingVisual = nil
                return .visual(pendingVisual)
            }
            guard let data = defaults.data(forKey: key) else { return nil }
            defaults.removeObject(forKey: key)
            return try? JSONDecoder().decode(AppIntentRoute.self, from: data)
        }
    }
}
