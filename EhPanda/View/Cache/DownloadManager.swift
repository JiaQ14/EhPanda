import SwiftUI
import ImageIO
import Kingfisher

struct DownloadConnectivity: Equatable {
    let online: Bool
    let cellular: Bool

    func permits(_ options: CacheDownloadOptions) -> Bool {
        online && (!cellular || options.allowsCellularAccess)
    }
}

extension CacheDownloadOptions {
    func replacingAccess(_ allowed: Bool) -> Self {
        Self(imageQuality: imageQuality, concurrentDownloads: concurrentDownloads,
             allowsCellularAccess: allowed, bypassesSNIFiltering: bypassesSNIFiltering)
    }
}

struct DownloadManager: View {
    let items: [GalleryCacheItem]
    @Binding var cellular: Bool
    var title: (GalleryCacheItem) -> String = { $0.displayTitle }
    let actions: (String) -> [GalleryListAction]
    let open: (GalleryCacheItem) -> Void
    private typealias Strings = L10n.Localizable.Beta

    var body: some View {
        let waiting = items.filter { $0.status == .queued }
        List {
            Toggle(Strings.wifi, systemImage: "wifi", isOn: Binding(get: { !cellular }, set: { cellular = !$0 }))
            if items.isEmpty {
                ContentUnavailableView(L10n.Localizable.Books.empty, systemImage: "checkmark.circle")
            }
            ForEach(items.filter { $0.status.isActive && $0.status != .queued }) { row($0) }
            if !waiting.isEmpty {
                Section(GalleryCacheStatus.queued.value) {
                    ForEach(waiting) { item in
                        row(item).swipeActions(edge: .leading) {
                            Button(Strings.priority, systemImage: "arrow.up.to.line") {
                                Task { await GalleryCacheManager.shared.reorderWaiting([item.id]) }
                            }.tint(.blue)
                        }
                    }
                    .onMove { source, destination in
                        var ids = waiting.map(\.id)
                        ids.move(fromOffsets: source, toOffset: destination)
                        Task { await GalleryCacheManager.shared.reorderWaiting(ids) }
                    }
                }
            }
            ForEach(items.filter { !$0.status.isActive }) { row($0) }
        }
    }

    private func row(_ item: GalleryCacheItem) -> some View {
        var commands = actions(item.id)
        let primary = commands.firstIndex { $0.edge == .leading }.map { commands.remove(at: $0) }
        return HStack {
            Button { open(item) } label: {
                HStack {
                    KFImage(item.coverFileURL ?? item.gallery.coverURL)
                        .downsampling(size: CGSize(width: 120, height: 180))
                        .resizable().scaledToFill().frame(width: 52, height: 76).clipped().cornerRadius(6)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title(item)).font(.subheadline.weight(.medium)).lineLimit(2)
                        ProgressView(value: item.progress)
                        Text(item.taskLabel + " · " + Strings.remaining(max(0, item.pageCount - item.cachedPageCount)))
                        DownloadRate(item: item)
                        if let message = item.errorDescription { Text(message).foregroundStyle(.red) }
                    }.font(.caption)
                }.contentShape(.rect)
            }.buttonStyle(.plain)
            if let primary {
                Button(primary.title, systemImage: primary.systemImage, action: primary.action)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            if !commands.isEmpty { GalleryListActionMenu(actions: commands) }
        }
    }
}

private struct DownloadRate: View {
    let item: GalleryCacheItem
    @State private var last: (Int64, Date)?
    @State private var speed: Int64 = 0

    var body: some View {
        HStack {
            Text(ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
            if item.status == .downloading {
                Text(ByteCountFormatter.string(fromByteCount: speed, countStyle: .file) + "/s")
            }
        }
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .onChange(of: item.byteCount, initial: true) { _, bytes in
            let now = Date.now
            if let last {
                let elapsed = now.timeIntervalSince(last.1)
                guard elapsed >= 0.5 else { return }
                speed = Int64(max(0, Double(bytes - last.0) / elapsed))
            }
            last = (bytes, now)
        }
        .task(id: item.byteCount) {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            speed = 0
        }
    }
}

struct LibraryRepair: Identifiable {
    let id: String
    let directory: UUID
    let pages: Set<Int>
}

extension GalleryCacheItem {
    var canRepair: Bool {
        guard let url = gallery.galleryURL, url.scheme == "https",
              let host = url.host, [Defaults.URL.ehentai.host, Defaults.URL.exhentai.host].contains(host),
              url.pathComponents.count >= 4, url.pathComponents[1] == "g", url.pathComponents[2] == id,
              !url.pathComponents[3].isEmpty else { return false }
        return !status.isActive && resumeOnLaunch != false && Self.isValidPageCount(pageCount)
    }
}

struct LibraryReport {
    var missing = [String]()
    var damaged = [String]()
    var duplicates = [String]()
    var unknown = [String]()
    var repairs = [LibraryRepair]()
    var count = 0
    var bytes: Int64 = 0

    static func readable(_ url: URL) -> Bool {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0,
                  CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 80,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) != nil else { return false }
            return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        }
    }

    // This path is read-only, including for folders without a recognized manifest.
    static func inspect(full: Bool, busy: Set<String>, root: URL) throws -> Self {
        var report = Self()
        let manager = GalleryCacheManager.shared
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let folders = try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        )
        var names = [String: [String]]()
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try Task.checkCancellation()
            guard let info = try? folder.resourceValues(forKeys: keys),
                  info.isDirectory == true, info.isSymbolicLink != true else { continue }
            let name = folder.lastPathComponent
            guard var item = manager.decodedCacheItem(from: folder) ??
                    JHenTaiCacheImporter.importItem(from: folder, maximumMetadataByteCount: 16 * 1024 * 1024)
            else {
                report.unknown.append(name)
                continue
            }
            item.folderName = name
            names[item.id, default: []].append(name)
            guard !busy.contains(item.id) else { continue }
            item.pageFiles = manager.reconciledPageFiles(item, in: folder)
            let pages = item.missingPages()
            if !pages.isEmpty {
                let sample = pages.prefix(15).map(String.init).joined(separator: ", ")
                report.missing.append(name + ": " + sample + (pages.count > 15 ? " … (\(pages.count))" : ""))
                if item.canRepair, let directory = item.directoryIdentifier {
                    report.repairs.append(.init(id: item.id, directory: directory, pages: Set(pages)))
                }
            }
            report.count += 1
            report.bytes += max(0, item.byteCount)
            if full {
                let images = item.localImages(in: folder)
                for page in images.keys.sorted() {
                    try Task.checkCancellation()
                    if let url = images[page], !readable(url) { report.damaged.append(name + " · #\(page)") }
                }
            }
        }
        report.duplicates = names.values.filter { $0.count > 1 }.map { $0.joined(separator: "\n") }.sorted()
        report.repairs.removeAll { names[$0.id]?.count != 1 }
        return report
    }
}

struct LibraryCheck: View {
    let items: [GalleryCacheItem]
    let options: CacheDownloadOptions
    @State private var report: LibraryReport?
    @State private var task: Task<Void, Never>?
    @State private var confirm = false
    @State private var full = false
    @State private var failure: String?
    private typealias Strings = L10n.Localizable.Beta

    var body: some View {
        Form {
            Section {
                LabeledContent(Strings.comics, value: (report?.count ?? items.count).formatted())
                let size = report?.bytes ?? items.reduce(Int64.zero) { $0 + $1.byteCount }
                LabeledContent(LibrarySort.size.title, value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }
            Section {
                Button(Strings.quick, systemImage: "checklist") { inspect(false) }
                Button(Strings.full, systemImage: "doc.text.magnifyingglass") { inspect(true) }
                if task != nil { ProgressView() }
                if let failure { Text(failure).foregroundStyle(.red) }
            }.disabled(task != nil)
            if let report {
                results(Strings.missing, report.missing)
                if full { results(Strings.damaged, report.damaged) }
                results(Strings.unknownFolder, report.unknown)
                results(Strings.duplicates, report.duplicates)
                Button(Strings.repair, systemImage: "arrow.down.circle") { confirm = true }
                    .disabled(report.repairs.isEmpty || task != nil)
            }
        }
        .appNavigationTitle(Strings.check)
        .onDisappear { task?.cancel() }
        .confirmationDialog(Strings.repairNote, isPresented: $confirm, titleVisibility: .visible) {
            Button(Strings.repair) {
                guard let report else { return }
                task = Task {
                    await GalleryCacheManager.shared.repair(report.repairs, options: options)
                    self.report = nil
                    task = nil
                }
            }
        }
    }

    private func results(_ title: String, _ rows: [String]) -> some View {
        DisclosureGroup {
            ForEach(rows.indices, id: \.self) { Text(rows[$0]).font(.footnote).textSelection(.enabled) }
        } label: { LabeledContent(title, value: rows.count.formatted()) }
        .disabled(rows.isEmpty)
    }

    private func inspect(_ full: Bool) {
        guard let root = FileUtil.galleryCachesDirectoryURL, task == nil else { return }
        self.full = full
        failure = nil
        report = nil
        let busy = Set(items.filter(\.status.isActive).map(\.id))
        task = Task {
            defer { task = nil }
            let worker = Task.detached(priority: .utility) {
                try LibraryReport.inspect(full: full, busy: busy, root: root)
            }
            do {
                report = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            } catch is CancellationError {
                return
            } catch { failure = error.localizedDescription }
        }
    }
}
