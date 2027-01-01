//
//  AppIntentRoute.swift
//  EhPanda
//

import Foundation
import os

// A result must still belong to the originating browsing session when delivered.
struct VisualSearchScope: Codable, Hashable, Sendable {
    enum Mode: String, Codable, Sendable {
        case online, disabled, privateBrowsing
    }

    let site: GalleryHost
    let mode: Mode
    private let generation: Int
    private let authorization: Int

    init(
        site: GalleryHost, allowedSite: GalleryHost?, isPrivate: Bool,
        generation: Int = BrowsingSession.snapshot.generation,
        authorization: Int = AppIntentPreferences.authorizationRevision
    ) {
        self.site = site
        self.generation = generation
        self.authorization = authorization
        if isPrivate {
            mode = .privateBrowsing
        } else {
            mode = allowedSite == site ? .online : .disabled
        }
    }

    var uploadHost: GalleryHost? { mode == .online ? site : nil }

    var hasCurrentAuthorization: Bool { authorization == AppIntentPreferences.authorizationRevision }

    var isCurrent: Bool {
        !Task.isCancelled && AppIntentPreferences.enablesVisualSearch && self == AppIntentPreferences.visualSearchScope
    }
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
    // In-flight requests and visual routes are process-local. Regranting permission
    // must not make a request captured before revocation valid again.
    private static let consent = OSAllocatedUnfairLock(initialState: (site: AppUtil.galleryHost, revision: 0))
    static var authorizationRevision: Int { consent.withLock { $0.revision } }

    static var enablesVisualSearch: Bool {
        UserDefaults.standard.bool(forKey: visualSearchKey)
    }

    static var visualSearchScope: VisualSearchScope {
        let revision = authorizationRevision
        let allowed = UserDefaults.standard.string(forKey: uploadKey).flatMap(GalleryHost.init(rawValue:))
        let session = BrowsingSession.snapshot
        return VisualSearchScope(
            site: AppUtil.galleryHost, allowedSite: enablesVisualSearch ? allowed : nil,
            isPrivate: session.recordingID == nil, generation: session.generation, authorization: revision
        )
    }

    @MainActor static func update(using setting: Setting) {
        let host = setting.enablesVisualSearch && setting.visualUploadHost == setting.galleryHost
            ? setting.visualUploadHost : nil
        let hostChanged = UserDefaults.standard.string(forKey: uploadKey) != host?.rawValue
        let enabledChanged = setting.enablesVisualSearch != enablesVisualSearch
        if hostChanged { UserDefaults.standard.set(host?.rawValue, forKey: uploadKey) }
        if enabledChanged { UserDefaults.standard.set(setting.enablesVisualSearch, forKey: visualSearchKey) }
        consent.withLock {
            if hostChanged || enabledChanged || $0.site != setting.galleryHost {
                $0.site = setting.galleryHost
                $0.revision &+= 1
            }
        }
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
