//
//  HomeShelves.swift
//  EhPanda
//

import SwiftUI
import Kingfisher
import ComposableArchitecture

enum HomeSectionType: String, CaseIterable, Identifiable {
    case resume, downloads, pinned, popular, frontpage, toplists
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .resume: "book"
        case .downloads: "arrow.down.circle"
        case .pinned: "pin"
        case .popular: "flame"
        case .frontpage: "newspaper"
        case .toplists: "chart.bar"
        }
    }

    var title: String {
        switch self {
        case .resume: L10n.Localizable.Books.resume
        case .pinned: L10n.Localizable.Session.pinnedGroups
        case .popular: L10n.Localizable.PopularView.Title.popular
        case .frontpage: L10n.Localizable.HomeView.Section.Title.frontpage
        case .toplists: L10n.Localizable.HomeView.Section.Title.toplists
        case .downloads: L10n.Localizable.Books.recent
        }
    }
}

struct HomeLayout: Equatable {
    var order = HomeSectionType.allCases
    var hidden = Set<HomeSectionType>()

    init(_ string: String = "") {
        var sections = [HomeSectionType]()
        for key in string.split(separator: ",") {
            let disabled = key.hasPrefix("-")
            guard let item = HomeSectionType(rawValue: String(disabled ? key.dropFirst() : key)),
                  !sections.contains(item) else { continue }
            if disabled { hidden.insert(item) }
            sections.append(item)
        }
        if !sections.contains(.pinned) { hidden.insert(.pinned) }
        order = sections + order.filter { !sections.contains($0) }
        if visible.isEmpty { hidden.remove(.popular) }
    }

    var visible: [HomeSectionType] { order.filter { !hidden.contains($0) } }
    var serialized: String {
        order.map { (hidden.contains($0) ? "-" : "") + $0.rawValue }.joined(separator: ",")
    }
}

struct HomeLayoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var layout: HomeLayout
    let save: (HomeLayout) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(layout.order) { section in
                    Toggle(section.title, systemImage: section.symbol, isOn: Binding(
                        get: { !layout.hidden.contains(section) },
                        set: { shown in
                            if shown { layout.hidden.remove(section) }
                            else { layout.hidden.insert(section) }
                        }
                    ))
                    .disabled(layout.visible == [section])
                }
                .onMove { layout.order.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L10n.Localizable.Books.editHome)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        save(layout)
                        dismiss()
                    }
                }
            }
        }
    }
}

struct HomeDownloads {
    static let previewCount = 12
    let galleries: [Gallery]
    let byID: [String: GalleryCacheItem]

    private struct Entry {
        let index: Int
        let date: Date
        let id: String

        func precedes(_ other: Entry) -> Bool {
            date == other.date ? id < other.id : date > other.date
        }
    }

    init(_ items: [GalleryCacheItem], japanese: Bool, preview: Bool) {
        var entries = [Entry]()
        entries.reserveCapacity(preview ? Self.previewCount : items.count)
        var seen = Set<String>(minimumCapacity: items.count)
        // The old dictionary kept the last complete item per ID. Deduplicate
        // before ranking so an older duplicate cannot displace a visible book.
        for index in items.indices.reversed() where items[index].isLibraryBook {
            let id = items[index].id
            guard seen.insert(id).inserted else { continue }
            let entry = Entry(index: index, date: items[index].createdDate, id: id)
            if preview {
                if entries.count == Self.previewCount {
                    guard entry.precedes(entries[Self.previewCount - 1]) else { continue }
                    entries.removeLast()
                }
                let position = entries.firstIndex { entry.precedes($0) } ?? entries.endIndex
                entries.insert(entry, at: position)
            } else {
                entries.append(entry)
            }
        }
        if !preview { entries.sort { $0.precedes($1) } }
        var local = [String: GalleryCacheItem](minimumCapacity: entries.count)
        galleries = entries.map { entry in
            let item = items[entry.index]
            local[entry.id] = item
            var gallery = item.gallery
            gallery.pageCount = item.pageCount
            if japanese, let title = item.detail.jpnTitle, !title.isEmpty { gallery.title = title }
            return gallery
        }
        byID = local
    }

    static func localBooks(
        in items: [GalleryCacheItem], matching galleries: [Gallery]? = nil
    ) -> [String: GalleryCacheItem] {
        var result = [String: GalleryCacheItem]()
        if let galleries {
            var needed = Set(galleries.map(\.id))
            guard !needed.isEmpty else { return [:] }
            for index in items.indices.reversed() where items[index].isLibraryBook {
                let id = items[index].id
                guard needed.remove(id) != nil else { continue }
                result[id] = items[index]
                if needed.isEmpty { break }
            }
        } else {
            result.reserveCapacity(items.count)
            for item in items where item.isLibraryBook { result[item.id] = item }
        }
        return result
    }
}

struct PinnedGroupPreview {
    private(set) var count = 0
    private(set) var covers = [GalleryCacheItem]()

    static func collect(
        from items: [GalleryCacheItem], pinned: [DownloadGroup], assignments: [String: UUID]
    ) -> [UUID: Self] {
        let groups = Dictionary(pinned.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var previews = [UUID: Self]()
        for index in items.indices where items[index].isLibraryBook {
            guard let groupID = assignments[items[index].id], let group = groups[groupID] else { continue }
            previews[groupID, default: Self()].include(items[index], cover: group.coverID)
        }
        return previews
    }

    private mutating func include(_ item: GalleryCacheItem, cover: String?) {
        count += 1
        // A selected cover may be well beyond the first four items.
        if let cover {
            if covers.first?.id == cover { return }
            if item.id == cover {
                covers = [item]
                return
            }
        }
        if covers.count < 4 { covers.append(item) }
    }
}

struct HomeShelf: View {
    let section: HomeSectionType
    private let books: GalleryListSnapshot
    private let covers: [String: GalleryCacheItem.CoverFile.Snapshot]
    private let localIDs: Set<String>
    private let showAll: () -> Void
    private let open: (Gallery) -> Void

    // The parent observes file refreshes. Pass their visible result, not a
    // changing generation or the full page maps, to the row and its buttons.
    init(section: HomeSectionType, galleries: [Gallery], downloads: [String: GalleryCacheItem],
         showAll: @escaping () -> Void, open: @escaping (Gallery) -> Void) {
        self.section = section
        let visible = Self.visibleBooks(galleries)
        books = GalleryListSnapshot(visible)
        covers = Self.coverSnapshots(for: visible, downloads: downloads)
        localIDs = Set(visible.lazy.map(\.id).filter { downloads[$0]?.coverFileName != nil })
        self.showAll = showAll
        self.open = open
    }

    static func visibleBooks(_ galleries: [Gallery]) -> [Gallery] {
        var seen = Set<String>()
        var books = [Gallery]()
        for gallery in galleries where seen.insert(gallery.id).inserted {
            books.append(gallery)
            if books.count == HomeDownloads.previewCount { break }
        }
        return books
    }

    static func coverSnapshots(
        for books: [Gallery], downloads: [String: GalleryCacheItem]
    ) -> [String: GalleryCacheItem.CoverFile.Snapshot] {
        guard !downloads.isEmpty else { return [:] }
        var files = [String: GalleryCacheItem.CoverFile]()
        for book in books {
            files[book.id] = downloads[book.id]?.coverFile
        }
        return GalleryCacheItem.CoverFile.snapshots(files)
    }

    var body: some View {
        return SubSection(title: section.title, showAllAction: showAll) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: GalleryStyle.spacing) {
                    ForEach(books) { entry in
                        let gallery = entry.gallery
                        Button { open(gallery) } label: {
                            ShelfBook(
                                gallery: gallery, cover: covers[gallery.id],
                                memoryOnly: localIDs.contains(gallery.id), progress: section == .resume
                            )
                            .equatable()
                            .frame(width: 116)
                        }
                        .buttonStyle(.plain)
                        .galleryContextMenu(gallery: gallery)
                        .id(gallery.id)
                    }
                }
                .scrollTargetLayout()
            }
            .id(section == .resume ? books.first?.id : nil)
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, GalleryStyle.gutter, for: .scrollContent)
        }
    }
}

// Compare the label only. The parent owns the latest actions and menus;
// reading progress and display scale remain independent view dependencies.
struct ShelfBook: View, Equatable {
    let gallery: Gallery
    let cover: GalleryCacheItem.CoverFile.Snapshot?
    private let memoryOnly: Bool
    let progress: Bool
    @Environment(\.displayScale) private var scale

    init(gallery: Gallery, local: GalleryCacheItem?, progress: Bool) {
        self.init(gallery: gallery, cover: local?.coverFile?.snapshot,
                  memoryOnly: local?.coverFileName != nil, progress: progress)
    }

    init(gallery: Gallery, cover: GalleryCacheItem.CoverFile.Snapshot?, memoryOnly: Bool, progress: Bool) {
        self.gallery = gallery
        self.cover = cover
        self.memoryOnly = memoryOnly
        self.progress = progress
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.progress == rhs.progress && lhs.memoryOnly == rhs.memoryOnly
            && lhs.cover == rhs.cover && lhs.gallery.hasSameContent(as: rhs.gallery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Color.clear.aspectRatio(Defaults.ImageSize.rowAspect, contentMode: .fit)
                .overlay {
                    let cacheKey = cover.map { $0.url.cacheKey + "|" + $0.revision }
                    KFImage.url(cover?.url ?? gallery.coverURL, cacheKey: cacheKey)
                        .placeholder { Color(.tertiarySystemFill) }
                        .downsampling(size: CGSize(width: 170 * scale, height: 240 * scale))
                        .cacheMemoryOnly(memoryOnly)
                        .backgroundDecode()
                        .cancelOnDisappear(true)
                        .loadDiskFileSynchronously(false)
                        .resizable()
                        .scaledToFill()
                }
                .overlay(alignment: .bottomLeading) { GalleryProgressOverlay(gallery: gallery) }
                .clipShape(.rect(cornerRadius: GalleryStyle.coverRadius))
            if progress {
                let record = ReadingLibrary.shared.record(gallery.id)
                Text("\(min(gallery.pageCount, record.page)) / \(gallery.pageCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(gallery.title)
                .lineLimit(2)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
        }
    }
}

enum LocalShelf: Hashable {
    case group(UUID?, String)
    case artist(String)

    var title: String {
        switch self {
        case .group(_, let name), .artist(let name): name
        }
    }

    func books(in items: [GalleryCacheItem], assignments: [String: UUID],
               tags: [String: [GalleryTag]]) -> [GalleryCacheItem] {
        items.filter { item in
            guard item.isLibraryBook else { return false }
            switch self {
            case .group(let id, _): return assignments[item.id] == id
            case .artist(let name):
                return LibraryGrouping.artist.values(of: item, tags: tags[item.id]).contains(name)
            }
        }
    }
}

struct LocalShelfView: View {
    let shelf: LocalShelf
    @Binding var setting: Setting
    let blurRadius: Double
    @AppStorage("library.sort") private var sort = LibrarySort.added
    @State private var items: [GalleryCacheItem]?
    @State private var selected: Gallery?
    @State private var failed = false

    var body: some View {
        Group {
            if let items {
                let books = LibraryFilter().select(items, sortedBy: sort, records: ReadingLibrary.shared.records,
                                                   displaysJapaneseTitle: setting.displaysJapaneseTitle)
                let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let galleries = books.map { item in
                    var book = item.gallery
                    book.pageCount = item.pageCount
                    if setting.displaysJapaneseTitle { book.title = item.displayTitle }
                    return book
                }
                ShelfGrid(section: .downloads, downloadsList: galleries, downloads: byID, open: { gallery in
                    guard let local = byID[gallery.id] else { return }
                    DatabaseClient.live.prepareDownload(local)
                    selected = gallery
                }, title: shelf.title)
                .fullScreenCover(item: $selected) { book in
                    ShelfReader(gallery: book, setting: $setting, blurRadius: blurRadius)
                        .environment(\.readerQueue, galleries.map { ReaderEntry(id: $0.id) })
                }
            } else if failed {
                ContentUnavailableView(L10n.Localizable.ErrorView.Title.tryLater, systemImage: "exclamationmark.triangle")
            } else {
                ProgressView()
            }
        }
        .task(id: shelf) {
            let books = await CacheClient.live.items().filter(\.isLibraryBook)
            guard !Task.isCancelled else { return }
            switch shelf {
            case .group:
                guard let library = try? await DownloadGroupStore.shared.snapshot() else { failed = true; return }
                items = shelf.books(in: books, assignments: library.assignments, tags: [:])
            case .artist:
                let tags = DatabaseClient.live.libraryTags(for: Set(books.map(\.id)))
                items = shelf.books(in: books, assignments: [:], tags: tags)
            }
        }
    }
}

// Navigation destinations can retain the same value when the download
// manifest is unchanged. Only mounted local labels need to recheck the file.
private struct GridShelfBook: View {
    let gallery: Gallery
    let local: GalleryCacheItem?
    let progress: Bool
    let cache: StoreOf<CacheReducer>?

    var body: some View {
        let _ = local?.coverFileName == nil ? nil : cache?.shelfRevision
        ShelfBook(gallery: gallery, local: local, progress: progress).equatable()
    }
}

struct ShelfGrid: View {
    let section: HomeSectionType
    let downloadsList: [Gallery]
    @State private var allRecent = [Gallery]()
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var confirming = false
    private var galleries: [Gallery] { section == .resume ? allRecent : downloadsList }
    let downloads: [String: GalleryCacheItem]
    let open: (Gallery) -> Void
    var title: String?
    var library: ReadingLibrary = .shared
    var cache: StoreOf<CacheReducer>?

    private func book(_ gallery: Gallery) -> some View {
        GridShelfBook(gallery: gallery, local: downloads[gallery.id], progress: section == .resume, cache: cache)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12, alignment: .top)],
                      spacing: 20) {
                ForEach(GalleryListSnapshot(galleries)) { entry in
                    let gallery = entry.gallery
                    if selecting {
                        Button {
                            if !selection.insert(gallery.id).inserted { selection.remove(gallery.id) }
                        } label: {
                            book(gallery).overlay(alignment: .topTrailing) {
                                Image(systemName: selection.contains(gallery.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title2).foregroundStyle(.white, Color.accentColor)
                                    .background(.black.opacity(0.4), in: .circle).padding(5)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection.contains(gallery.id) ? .isSelected : [])
                    } else {
                        Button { open(gallery) } label: { book(gallery) }
                            .buttonStyle(.plain)
                            .galleryContextMenu(gallery: gallery)
                    }
                }
            }
            .padding()
        }
        .overlay {
            if galleries.isEmpty {
                ContentUnavailableView(L10n.Localizable.Books.empty, systemImage: "books.vertical")
            }
        }
        .appNavigationTitle(title ?? section.title)
        .toolbar(DeviceUtil.isPhone && selecting ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if section == .resume, !galleries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    if selecting {
                        Button(role: .cancel) { endSelection() }
                    } else {
                        Button(L10n.Localizable.Session.select, systemImage: "checklist") { selecting = true }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack {
                    Button(L10n.Localizable.DownloadGroups.selectAll) { selection = Set(galleries.map(\.id)) }
                    Spacer()
                    Text(selection.count.formatted()).monospacedDigit()
                    Spacer()
                    Button(L10n.Localizable.Books.hide, systemImage: "minus.circle") { confirming = true }
                        .labelStyle(.iconOnly)
                        .disabled(selection.isEmpty)
                }
                .padding().glassEffect().padding(.horizontal)
                .confirmationDialog(L10n.Localizable.Books.hide, isPresented: $confirming, titleVisibility: .visible) {
                    Button(L10n.Localizable.ConfirmationDialog.Button.remove, role: .destructive) {
                        library.hide(selection)
                        endSelection()
                    }
                }
            }
        }
        .onChange(of: library.recentsVersion, initial: true) {
            if section == .resume {
                allRecent = library.continueReading()
                selection.formIntersection(allRecent.map(\.id))
                if allRecent.isEmpty { endSelection() }
            }
        }
    }

    private func endSelection() {
        selecting = false
        selection.removeAll()
    }
}
