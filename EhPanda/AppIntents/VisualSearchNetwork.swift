//
//  VisualSearchNetwork.swift
//  EhPanda
//

import CryptoKit
import Foundation
import ImageIO
import Kanna
import UniformTypeIdentifiers

enum VisualImage {
    static func thumbnail(_ data: Data, maxSize: Int = 240) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // Render pixels into a fresh image, never forward the original file or EXIF.
    static func jpeg(_ image: CGImage, maxSize: Int) -> Data? {
        let scale = min(1, CGFloat(maxSize) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        let data = NSMutableData()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rendered = context.makeImage() else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
        CGImageDestinationAddImage(destination, rendered, options)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

struct VisualRemoteMatches {
    var galleries = [Gallery]()
    var imageIDs = Set<String>()
    var failed = false
    var exactFile = false
}

// Camera preview and "Show more" may request the same upload back to back.
// Retain only the latest digest and response, never the image or multipart data.
actor VisualUploadCache {
    static let shared = VisualUploadCache()

    struct Key: Hashable {
        let scope: VisualSearchScope
        let digest: SHA256.Digest
    }

    private struct Upload {
        let id: UUID
        let worker: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<VisualRemoteMatches, Never>]
    }

    private var pending = [Key: Upload]()
    private var last: (key: Key, page: VisualRemoteMatches, expires: ContinuousClock.Instant)?

    func matches(
        for key: Key, upload: @escaping @Sendable () async -> VisualRemoteMatches
    ) async -> VisualRemoteMatches {
        guard key.scope.isCurrent, key.scope.uploadHost != nil else { return .init() }
        if let hit = page(for: key) { return hit }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                guard !Task.isCancelled else { return waiter.resume(returning: .init()) }
                if pending[key] != nil {
                    pending[key]?.waiters[id] = waiter
                    return
                }
                let worker = Task {
                    let page = await upload()
                    // Cancelled workers have been detached by clear() or the last
                    // waiter. Never resolve a newer upload for the same key.
                    guard pending[key]?.id == id, let active = pending.removeValue(forKey: key) else { return }
                    let current = key.scope.isCurrent
                    if current { store(page, for: key) }
                    for listener in active.waiters.values { listener.resume(returning: current ? page : .init()) }
                }
                pending[key] = Upload(id: id, worker: worker, waiters: [id: waiter])
            }
        } onCancel: {
            Task { await self.cancel(id, for: key) }
        }
    }

    private func cancel(_ id: UUID, for key: Key) {
        guard let waiter = pending[key]?.waiters.removeValue(forKey: id) else { return }
        if pending[key]?.waiters.isEmpty == true { pending.removeValue(forKey: key)?.worker.cancel() }
        waiter.resume(returning: .init())
    }

    func page(for key: Key) -> VisualRemoteMatches? {
        guard let last, last.key == key, last.expires > .now, key.scope.hasCurrentAuthorization else { return nil }
        return last.page
    }

    func store(_ page: VisualRemoteMatches, for key: Key) {
        // An old request can reach this actor after a clear and a fresh upload.
        guard !page.failed, !Task.isCancelled, key.scope.hasCurrentAuthorization else { return }
        last = (key, page, .now + .seconds(20))
    }

    func clear() {
        last = nil
        for active in pending.values {
            active.worker.cancel()
            for waiter in active.waiters.values { waiter.resume(returning: .init()) }
        }
        pending.removeAll()
    }
}

struct VisualSearchNetwork {
    let session: URLSession

    // The site's file index uses the original byte stream, not a re-rendered JPEG.
    // Only the identifier crosses this boundary. Camera pixel buffers have no file ID.
    struct FileID: Sendable {
        let value: String

        init(data: Data) {
            value = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        func request(site: GalleryHost) -> URLRequest {
            let url = site.url.appending(queryItems: ["f_shash": value])
            return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        }
    }

    // The upload endpoint redirects to a results GET. Never forward an image body to another URL.
    final class Redirects: NSObject, URLSessionTaskDelegate {
        let site: GalleryHost
        init(site: GalleryHost) { self.site = site }

        func allows(_ request: URLRequest) -> Bool {
            guard let url = request.url, url.scheme == "https", url.host == site.url.host,
                  url.port == nil || url.port == 443, url.user == nil, url.password == nil,
                  request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil
            else { return false }
            return true
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(allows(request) ? request : nil)
        }
    }

    static func uploadRequest(jpeg: Data, site: GalleryHost) -> URLRequest? {
        let endpoint = site == .ehentai
            ? "https://upld.e-hentai.org/image_lookup.php"
            : "https://upld.exhentai.org/upld/image_lookup.php"
        guard let url = URL(string: endpoint) else { return nil }
        let boundary = UUID().uuidString
        var body = Data()
        for (key, value) in [("fs_similar", "on"), ("f_sfile", "File Search")] {
            let field = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n"
            body.append(Data(field.utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"sfile\"; filename=\"search.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(site.url.absoluteString, forHTTPHeaderField: "Referer")
        request.httpBody = body
        return request
    }

    func search(
        image: CGImage, queries: [String], filter: Filter, scope: VisualSearchScope, epoch: Int?,
        fileID: FileID? = nil
    ) async -> VisualRemoteMatches {
        guard scope.isCurrent else { return .init() }
        var retryAfter: ContinuousClock.Instant?
        var fileFailed = false
        if let fileID, let site = scope.uploadHost, BrowsingSession.canRecord(epoch) {
            retryAfter = .now + .seconds(3)
            let exact = await fetch(fileID.request(site: site), scope: scope, upload: site, fileID: fileID)
            guard scope.isCurrent, BrowsingSession.canRecord(epoch) else { return .init() }
            if !exact.imageIDs.isEmpty { return exact }
            fileFailed = exact.failed
        }
        let deadline = retryAfter
        return await withTaskGroup(of: (Int, VisualRemoteMatches).self) { group in
            for (position, query) in queries.prefix(2).enumerated() {
                let request = URLRequest(url: URLUtil.searchList(keyword: query, filter: filter), timeoutInterval: 4)
                guard request.url?.host == scope.site.url.host else { continue }
                group.addTask { (position + 1, await fetch(request, scope: scope, upload: nil)) }
            }
            if scope.uploadHost != nil, let epoch, BrowsingSession.canRecord(epoch) {
                group.addTask {
                    // File search is rate limited. Do not immediately follow a miss with another upload.
                    if let deadline { try? await Task.sleep(until: deadline, clock: .continuous) }
                    return (0, await imageMatches(image, scope: scope, epoch: epoch))
                }
            }
            // Preserve the site's image rank even when the text response arrives first.
            var pages = [Int: VisualRemoteMatches]()
            for await (position, page) in group { pages[position] = page }
            var combined = VisualRemoteMatches()
            for page in pages.keys.sorted().compactMap({ pages[$0] }) {
                combined.galleries.appendUniqueGalleries(page.galleries)
                combined.imageIDs.formUnion(page.imageIDs)
                combined.failed = combined.failed || page.failed
            }
            if fileFailed && combined.imageIDs.isEmpty { combined.failed = true }
            return combined
        }
    }

    private func imageMatches(_ image: CGImage, scope: VisualSearchScope, epoch: Int) async -> VisualRemoteMatches {
        guard scope.isCurrent, let site = scope.uploadHost else { return .init() }
        guard let jpeg = VisualImage.jpeg(image, maxSize: 1280) else { return .init(failed: true) }
        let key = VisualUploadCache.Key(scope: scope, digest: SHA256.hash(data: jpeg))
        guard BrowsingSession.canRecord(epoch), scope.isCurrent else { return .init() }
        let page = await VisualUploadCache.shared.matches(for: key) {
            guard scope.isCurrent, BrowsingSession.canRecord(epoch),
                  let request = Self.uploadRequest(jpeg: jpeg, site: site) else { return .init(failed: true) }
            return await fetch(request, scope: scope, upload: site)
        }
        return scope.isCurrent && BrowsingSession.canRecord(epoch) ? page : .init()
    }

    private func fetch(
        _ request: URLRequest, scope: VisualSearchScope, upload: GalleryHost?, fileID: FileID? = nil
    ) async -> VisualRemoteMatches {
        guard scope.isCurrent else { return .init() }
        if let upload, scope.uploadHost != upload { return .init() }
        do {
            let (data, response) = try await session.data(for: request, delegate: upload.map(Redirects.init))
            guard scope.isCurrent else { return .init() }
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  let url = response.url else { return .init(failed: true) }
            return try Self.parse(data, url: url, upload: upload, fileID: fileID)
        } catch {
            return .init(failed: true)
        }
    }

    static func parse(
        _ data: Data, url: URL, upload: GalleryHost?, fileID: FileID? = nil
    ) throws -> VisualRemoteMatches {
        if let upload {
            // A redirect to a login page or the unfiltered front page is not a visual hit.
            let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .filter { $0.name == "f_shash" }
            guard url.scheme == "https", url.host == upload.url.host, ids?.count == 1,
                  let value = ids?.first?.value, !value.isEmpty,
                  fileID == nil || fileID?.value == value else { return .init(failed: true) }
        }
        let doc = try Kanna.HTML(html: data, encoding: .utf8)
        if doc.text?.contains("No hits found") == true { return .init() }
        let galleries = try Parser.parseGalleries(doc: doc).filter { $0.id.isValidGID }
        return .init(galleries: galleries, imageIDs: upload == nil ? [] : Set(galleries.map(\.id)),
                     failed: galleries.isEmpty, exactFile: fileID != nil && upload != nil && !galleries.isEmpty)
    }
}
