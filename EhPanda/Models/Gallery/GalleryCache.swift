//
//  GalleryCache.swift
//  EhPanda
//

import Foundation
import Darwin

enum CacheImageQuality: Int, Codable, CaseIterable, Identifiable {
    var id: Int { rawValue }

    case standard
    case original
}

struct CacheDownloadOptions: Equatable {
    let imageQuality: CacheImageQuality
    let concurrentDownloads: Int
    let allowsCellularAccess: Bool
    let bypassesSNIFiltering: Bool

    init(
        imageQuality: CacheImageQuality,
        concurrentDownloads: Int,
        allowsCellularAccess: Bool,
        bypassesSNIFiltering: Bool = false
    ) {
        self.imageQuality = imageQuality
        self.concurrentDownloads = min(max(concurrentDownloads, 1), 6)
        self.allowsCellularAccess = allowsCellularAccess
        self.bypassesSNIFiltering = bypassesSNIFiltering
    }

    init(setting: Setting) {
        self.init(
            imageQuality: setting.cacheImageQuality,
            concurrentDownloads: setting.cacheConcurrentDownloads,
            allowsCellularAccess: setting.cacheAllowsCellularAccess,
            bypassesSNIFiltering: setting.bypassesSNIFiltering
        )
    }
}

struct GalleryCacheImageSnapshot: Equatable {
    static let empty = Self(
        directoryIdentifier: nil,
        pageIdentifiers: [:],
        urls: [:]
    )

    let directoryIdentifier: UUID?
    let pageIdentifiers: [Int: UUID]
    let urls: [Int: URL]
}

enum GalleryCacheStatus: String, Codable, Equatable {
    case queued
    case resolving
    case downloading
    case paused
    case completed
    case failed

    var isActive: Bool {
        switch self {
        case .queued, .resolving, .downloading:
            return true
        case .paused, .completed, .failed:
            return false
        }
    }

    var value: String {
        switch self {
        case .queued:
            return L10n.Localizable.CacheView.Status.queued
        case .resolving:
            return L10n.Localizable.CacheView.Status.resolving
        case .downloading:
            return L10n.Localizable.CacheView.Status.downloading
        case .paused:
            return L10n.Localizable.CacheView.Status.paused
        case .completed:
            return L10n.Localizable.CacheView.Status.completed
        case .failed:
            return L10n.Localizable.CacheView.Status.failed
        }
    }
}

struct GalleryCacheItem: Codable, Equatable, Identifiable {
    static let manifestFileName = ".ehpanda-cache.json"
    static let maximumPageCount = 10_000

    var id: String { gallery.id }
    var cachedPageCount: Int {
        guard Self.isValidPageCount(pageCount) else { return 0 }
        return pageFiles.keys.lazy.filter { index in
            index >= 1 && index <= pageCount
        }.count
    }
    var progress: Double {
        guard pageCount > 0 else { return 0 }
        return Double(cachedPageCount) / Double(pageCount)
    }
    var hasAllPages: Bool {
        pageCount > 0 && cachedPageCount == pageCount
    }
    var isComplete: Bool {
        status == .completed && hasAllPages
    }
    var displayTitle: String {
        displayTitle(preferJapanese: true)
    }
    func displayTitle(preferJapanese: Bool) -> String {
        if preferJapanese, let title = detail.jpnTitle, !title.isEmpty { return title }
        return detail.title.isEmpty ? gallery.title : detail.title
    }
    private static func directoryURL(named folderName: String) -> URL? {
        guard let rootURL = FileUtil.galleryCachesDirectoryURL else { return nil }
        return Self.validatedChildURL(
            named: folderName,
            in: rootURL,
            isDirectory: true,
            allowsMissing: true
        )
    }
    var directoryURL: URL? { Self.directoryURL(named: folderName) }

    // Keep only enough metadata to compare covers. Resolve and validate paths
    // at use time, including when a file was replaced outside the app.
    struct CoverFile: Equatable {
        let folder: String
        let name: String
        let directoryID: UUID?
        let updated: Date

        var url: URL? {
            guard let directory = GalleryCacheItem.directoryURL(named: folder) else { return nil }
            return GalleryCacheItem.validatedChildURL(named: name, in: directory)
        }

        struct Snapshot: Equatable {
            let url: URL
            let revision: String
        }

        var snapshot: Snapshot? {
            Self.withRoot { root, base in snapshot(in: root, relativeTo: base) }
        }

        // Share only the validated root, and only for this synchronous batch.
        static func snapshots(_ files: [String: Self]) -> [String: Snapshot] {
            guard !files.isEmpty else { return [:] }
            return withRoot { root, base in
                files.compactMapValues { $0.snapshot(in: root, relativeTo: base) }
            } ?? [:]
        }

        private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

        private static func withRoot<Result>(_ resolve: (URL, Int32) -> Result?) -> Result? {
            guard let root = FileUtil.galleryCachesDirectoryURL else { return nil }
            let base = open(root.path, flags)
            guard base >= 0 else { return nil }
            defer { close(base) }
            return resolve(root, base)
        }

        // A path alone can't distinguish a cover replaced in Files. Check both
        // untrusted components without following links, and reuse the file stat.
        private func snapshot(in root: URL, relativeTo base: Int32) -> Snapshot? {
            guard GalleryCacheItem.isFileComponent(folder), GalleryCacheItem.isFileComponent(name) else { return nil }
            let directory = openat(base, folder, Self.flags)
            guard directory >= 0 else { return nil }
            defer { close(directory) }
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { return nil }
            let path = root.appendingPathComponent(folder, isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
            let modified = info.st_mtimespec
            let revision = "\(info.st_dev):\(info.st_ino):\(modified.tv_sec):\(modified.tv_nsec):\(info.st_size)"
            return Snapshot(url: path, revision: revision)
        }
    }

    var coverFile: CoverFile? {
        guard let coverFileName else { return nil }
        return CoverFile(folder: folderName, name: coverFileName, directoryID: directoryIdentifier, updated: updatedDate)
    }
    var coverFileURL: URL? { coverFile?.url }

    func localImages(in directoryURL: URL) -> [Int: URL] {
        let parent = directoryURL.standardizedFileURL
        var result = [Int: URL]()
        forEachLocalPage(in: parent) { index, name, _ in
            result[index] = parent.appendingPathComponent(name, isDirectory: false)
        }
        return result
    }

    // Pin the parent once. A single filename and AT_SYMLINK_NOFOLLOW keep each
    // lookup inside this directory, including when a page was replaced by a link.
    func forEachLocalPage(in directory: URL, _ visit: (Int, String, Int64) -> Void) {
        guard Self.isValidPageCount(pageCount), !pageFiles.isEmpty, directory.isFileURL else { return }
        // URL.path omits the directory URL's trailing slash; a slash would
        // cause open() to traverse a symlink before checking O_NOFOLLOW.
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var info = stat()
        for (index, name) in pageFiles {
            guard (1...pageCount).contains(index), Self.isFileComponent(name),
                  fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { continue }
            visit(index, name, info.st_size)
        }
    }

    func managedPageURL(_ index: Int, in directory: URL) -> URL? {
        guard Self.isValidPageCount(pageCount), (1...pageCount).contains(index),
              let name = pageFiles[index], Self.isFileComponent(name) else { return nil }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    private static func isFileComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.utf8.contains(0) && !name.utf8.contains(UInt8(ascii: "/"))
    }

    let gallery: Gallery
    let detail: GalleryDetail
    var folderName: String
    let pageCount: Int
    let createdDate: Date
    var directoryIdentifier: UUID?

    var status: GalleryCacheStatus
    var imageQuality: CacheImageQuality
    var updatedDate: Date
    var byteCount: Int64
    var errorDescription: String?
    var pageFailures: [Int: String]?
    var retryPage: Int?
    var resumeOnLaunch: Bool?
    var waitingForNetwork: Bool?
    var shouldRestore: Bool { status == .paused && resumeOnLaunch == true && !isComplete }

    var taskLabel: String {
        if waitingForNetwork == true { return L10n.Localizable.Beta.waiting }
        if status == .paused, let resumeOnLaunch {
            return resumeOnLaunch ? L10n.Localizable.Beta.interrupted : L10n.Localizable.Beta.manual
        }
        return status.value
    }
    var coverFileName: String?
    var pageFiles: [Int: String]
    var pageIdentifiers: [Int: UUID]?
    var remoteImageURLs: [Int: URL]
    var originalImageURLs: [Int: URL]

    func missingPages(only page: Int? = nil) -> [Int] {
        guard Self.isValidPageCount(pageCount) else { return [] }
        if let page {
            return (1...pageCount).contains(page) && pageFiles[page] == nil ? [page] : []
        }
        return (1...pageCount).filter { pageFiles[$0] == nil }
    }

    static func isValidPageCount(_ pageCount: Int) -> Bool {
        (1...maximumPageCount).contains(pageCount)
    }
}

struct DownloadGroup: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var coverID: String?
    var icon: String?
    var tint: Int?
    var pinned: Bool?
}

enum DownloadGroupFilter: Hashable {
    case all
    case ungrouped
    case group(UUID)

    func includes(_ gid: String, in library: DownloadGroupLibrary) -> Bool {
        switch self {
        case .all: return true
        case .ungrouped: return library.assignments[gid] == nil
        case .group(let id): return library.assignments[gid] == id
        }
    }
}

enum DownloadGroupMutation: Equatable {
    case cover(UUID, String?)
    case style(UUID, icon: String?, tint: Int?, pinned: Bool)
    case order([UUID])
    case create(UUID, String)
    case rename(UUID, String)
    case delete(UUID)
    case assign(Set<String>, UUID?)
}

enum DownloadGroupError: Error, Equatable {
    case invalidName
    case duplicateName
    case missingGroup
    case storage

    var message: String {
        switch self {
        case .invalidName: return L10n.Localizable.DownloadGroups.Error.invalidName
        case .duplicateName: return L10n.Localizable.DownloadGroups.Error.duplicateName
        case .missingGroup: return L10n.Localizable.DownloadGroups.Error.missingGroup
        case .storage: return L10n.Localizable.DownloadGroups.Error.storage
        }
    }
}

struct DownloadGroupLibrary: Codable, Equatable {
    var schemaVersion = 1
    var groups = [DownloadGroup]()
    // Gallery IDs survive folder renames, rescans and interrupted downloads.
    var assignments = [String: UUID]()

    mutating func apply(_ mutation: DownloadGroupMutation) throws {
        switch mutation {
        case .style(let id, let icon, let tint, let pinned):
            guard let index = groups.firstIndex(where: { $0.id == id }) else { throw DownloadGroupError.missingGroup }
            groups[index].icon = icon
            groups[index].tint = tint
            groups[index].pinned = pinned
            groups = groups.filter { $0.pinned == true } + groups.filter { $0.pinned != true }
        case .order(let ids):
            guard ids.count == groups.count, Set(ids) == Set(groups.map(\.id)) else { throw DownloadGroupError.missingGroup }
            let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
            let ordered = ids.compactMap { byID[$0] }
            groups = ordered.filter { $0.pinned == true } + ordered.filter { $0.pinned != true }
        case .cover(let id, let gid):
            guard let index = groups.firstIndex(where: { $0.id == id }),
                  gid == nil || gid.map({ assignments[$0] == id }) == true
            else { throw DownloadGroupError.missingGroup }
            groups[index].coverID = gid
        case .create(let id, let name):
            guard !groups.contains(where: { $0.id == id }) else { return }
            groups.append(.init(id: id, name: try validatedName(name)))
        case .rename(let id, let name):
            guard let index = groups.firstIndex(where: { $0.id == id }) else {
                throw DownloadGroupError.missingGroup
            }
            groups[index].name = try validatedName(name, excluding: id)
        case .delete(let id):
            groups.removeAll { $0.id == id }
            assignments = assignments.filter { $0.value != id }
        case .assign(let gids, let groupID):
            if let groupID, !groups.contains(where: { $0.id == groupID }) {
                throw DownloadGroupError.missingGroup
            }
            for index in groups.indices where groups[index].id != groupID {
                if let cover = groups[index].coverID, gids.contains(cover) {
                    groups[index].coverID = nil
                }
            }
            for gid in gids where !gid.isEmpty {
                assignments[gid] = groupID
            }
        }
    }

    private func validatedName(_ name: String, excluding id: UUID? = nil) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { throw DownloadGroupError.invalidName }
        guard !groups.contains(where: {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else { throw DownloadGroupError.duplicateName }
        return name
    }
}

private extension GalleryCacheItem {
    static func validatedChildURL(
        named name: String,
        in parentURL: URL,
        isDirectory: Bool = false,
        allowsMissing: Bool = false
    ) -> URL? {
        guard let childURL = childURL(named: name, in: parentURL, isDirectory: isDirectory) else {
            return nil
        }
        let standardizedParent = parentURL.standardizedFileURL
        let resolvedParent = standardizedParent.resolvingSymlinksInPath()
        let resolvedChild = childURL.resolvingSymlinksInPath()
        guard resolvedChild.deletingLastPathComponent() == resolvedParent else { return nil }
        if let resourceValues = try? childURL.resourceValues(
            forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        ) {
            guard resourceValues.isSymbolicLink != true else { return nil }
            if isDirectory {
                guard resourceValues.isDirectory == true else { return nil }
            } else {
                guard resourceValues.isRegularFile == true else { return nil }
            }
        } else if !allowsMissing {
            return nil
        }
        return childURL
    }

    static func childURL(
        named name: String,
        in parentURL: URL,
        isDirectory: Bool = false
    ) -> URL? {
        guard isFileComponent(name) else { return nil }

        let standardizedParent = parentURL.standardizedFileURL
        let childURL = standardizedParent
            .appendingPathComponent(name, isDirectory: isDirectory)
            .standardizedFileURL
        guard childURL.deletingLastPathComponent() == standardizedParent else { return nil }
        return childURL
    }
}
