import SwiftUI
import Kingfisher

struct SmartGroup: Codable, Hashable, Identifiable {
    var id = UUID()
    var name = ""
    var all = true
    var rules = [Rule()]

    enum Field: String, Codable, CaseIterable {
        case status, language, artist, category, tag, pages, size, added, lastRead, bookmarked, group

        var title: String {
            switch self {
            case .status: L10n.Localizable.Beta.state
            case .language: LibraryGrouping.language.label
            case .artist: LibraryGrouping.artist.label
            case .category: L10n.Localizable.GalleryInfosView.Title.category
            case .tag: LibraryGrouping.tag.label
            case .pages: LibrarySort.pages.title
            case .size: LibrarySort.size.title
            case .added: LibrarySort.added.title
            case .lastRead: LibrarySort.lastRead.title
            case .bookmarked: L10n.Localizable.Books.bookmarks
            case .group: LibraryGrouping.groups.label
            }
        }
    }

    struct Rule: Codable, Hashable, Identifiable {
        var id = UUID()
        var field = Field.status
        var value = ReadingStatus.unread.rawValue
        var positive = true
        var date = Date.now

        var valid: Bool {
            switch field {
            case .added, .lastRead, .bookmarked: return true
            case .pages, .size: return (0...Int.max / 1_048_576).contains(Int(value) ?? -1)
            default: return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }

        func matches(_ item: GalleryCacheItem, record: ReadingRecord, tags: [GalleryTag]?, group: UUID?) -> Bool {
            guard valid else { return false }
            switch field {
            case .status: return record.status(total: item.pageCount).rawValue == value
            case .category: return item.gallery.category.rawValue == value
            case .language: return item.detail.language.rawValue == value
            case .group: return group?.uuidString == value
            case .bookmarked: return !record.metadata.bookmarks.isEmpty == positive
            case .artist, .tag:
                let kind: LibraryGrouping = field == .artist ? .artist : .tag
                let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return kind.containsValue(of: item, tags: tags) { $0.localizedCaseInsensitiveContains(query) }
            case .pages, .size:
                let number = field == .pages ? Int64(item.pageCount) : item.byteCount
                let threshold = (Int64(value) ?? 0) * (field == .size ? 1_048_576 : 1)
                return positive ? number > threshold : number < threshold
            case .added, .lastRead:
                guard let timestamp = field == .added ? item.createdDate : record.metadata.lastRead else { return false }
                return (timestamp >= Calendar.current.startOfDay(for: date)) == positive
            }
        }
    }

    func matches(_ item: GalleryCacheItem, record: ReadingRecord, tags: [GalleryTag]?, group: UUID?) -> Bool {
        guard item.isLibraryBook, !rules.isEmpty else { return false }
        for rule in rules where rule.matches(item, record: record, tags: tags, group: group) != all {
            return !all
        }
        return all
    }
}

struct SmartGroupEditor: View {
    @State var draft: SmartGroup
    let items: [GalleryCacheItem]
    let groups: DownloadGroupLibrary
    let tags: [String: [GalleryTag]]
    let save: (SmartGroup?) -> Void
    let existing: Bool
    @Environment(\.dismiss) private var dismiss
    private typealias Strings = L10n.Localizable.Beta

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.Localizable.DownloadGroups.name, text: $draft.name)
                    Picker(Strings.smart, selection: $draft.all) {
                        Text(Strings.matchAll).tag(true)
                        Text(Strings.matchAny).tag(false)
                    }.pickerStyle(.segmented)
                }
                ForEach($draft.rules) { $rule in
                    Section {
                        HStack {
                            Picker(Strings.condition, selection: Binding(get: { rule.field }, set: { field in
                                rule = .init(id: rule.id, field: field, value: defaultValue(field))
                            })) {
                                ForEach(SmartGroup.Field.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden()
                            Spacer()
                            Button(role: .destructive) { draft.rules.removeAll { $0.id == rule.id } } label: {
                                Image(systemName: "minus.circle")
                            }.disabled(draft.rules.count == 1).buttonStyle(.borderless)
                        }
                        if rule.field == .bookmarked {
                            condition($rule)
                        } else {
                            condition($rule).labelsHidden()
                        }
                    }
                }
                Section {
                    Button(Strings.condition, systemImage: "plus") { draft.rules.append(.init()) }
                    let records = ReadingLibrary.shared.records
                    let count = items.count { draft.matches($0, record: records[$0.id] ?? .init(),
                                                            tags: tags[$0.id], group: groups.assignments[$0.id]) }
                    Text(Strings.matches(count)).foregroundStyle(.secondary)
                }
                if existing {
                    Button(L10n.Localizable.DownloadGroups.delete, role: .destructive) { save(nil); dismiss() }
                }
            }
            .navigationTitle(Strings.smart)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        save(draft)
                        dismiss()
                    }.disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               !draft.rules.allSatisfy(\.valid))
                }
            }
        }
    }

    private var languages: [Language] {
        Set(items.map(\.detail.language)).sorted { $0.value < $1.value }
    }

    private func defaultValue(_ field: SmartGroup.Field) -> String {
        switch field {
        case .status: ReadingStatus.unread.rawValue
        case .language: languages.first?.rawValue ?? ""
        case .category: Category.allCases.first?.rawValue ?? ""
        case .group: groups.groups.first?.id.uuidString ?? ""
        default: ""
        }
    }

    @ViewBuilder private func condition(_ binding: Binding<SmartGroup.Rule>) -> some View {
        let field = binding.wrappedValue.field
        switch field {
        case .artist, .tag:
            TextField(Strings.contains, text: binding.value)
        case .added, .lastRead:
            Picker(field.title, selection: binding.positive) {
                Text(Strings.since).tag(true)
                Text(Strings.before).tag(false)
            }
            DatePicker(field.title, selection: binding.date, displayedComponents: .date)
        case .bookmarked: Toggle(Strings.has, isOn: binding.positive)
        case .size, .pages:
            HStack {
                Picker(field.title, selection: binding.positive) {
                    Text(">").tag(true)
                    Text("<").tag(false)
                }.labelsHidden()
                TextField(field == .size ? "MiB" : field.title, text: binding.value).keyboardType(.numberPad)
                if field == .size { Text("MiB") }
            }
        default:
            Picker(field.title, selection: binding.value) {
                switch field {
                case .status:
                    ForEach(ReadingStatus.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                case .language:
                    ForEach(languages, id: \.self) { Text($0.value).tag($0.rawValue) }
                case .category:
                    ForEach(Category.allCases) { Text($0.value).tag($0.rawValue) }
                default:
                    ForEach(groups.groups) { Text($0.name).tag($0.id.uuidString) }
                }
            }
        }
    }
}

struct DownloadGroupPreview {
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

    mutating func include(_ item: GalleryCacheItem, cover: String?, limit: Int = 4) {
        count += 1
        // A selected cover may be well beyond the visible prefix.
        if let cover {
            if covers.first?.id == cover { return }
            if item.id == cover {
                covers = [item]
                return
            }
        }
        if covers.count < limit { covers.append(item) }
    }
}

// Build only the two cover candidates per button. Count every eligible book,
// including custom covers found after the visible prefix.
struct LibraryGroupStrip {
    private(set) var all = DownloadGroupPreview()
    private(set) var ungrouped = DownloadGroupPreview()
    private(set) var groups = [UUID: DownloadGroupPreview]()

    init(items: [GalleryCacheItem], library: DownloadGroupLibrary) {
        let custom = Dictionary(library.groups.compactMap { group in
            group.coverID.map { (group.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        for index in items.indices where items[index].isLibraryBook {
            all.include(items[index], cover: nil, limit: 2)
            if let id = library.assignments[items[index].id] {
                groups[id, default: .init()].include(items[index], cover: custom[id], limit: 2)
            } else {
                ungrouped.include(items[index], cover: nil, limit: 2)
            }
        }
    }
}

struct LibraryIndex {
    struct Version: Equatable {
        let date: Date
        let directory: UUID?
        let language: Language
        let tags: GalleryTags
    }

    // An imported manifest can preserve both the gallery ID and the original timestamp.
    static func versions(for items: [GalleryCacheItem]) -> [String: Version] {
        var versions = [String: Version](minimumCapacity: items.count)
        for idx in items.indices where items[idx].isLibraryBook {
            versions[items[idx].id] = Version(
                date: items[idx].updatedDate, directory: items[idx].directoryIdentifier,
                language: items[idx].detail.language, tags: items[idx].gallery.tagSnapshot
            )
        }
        return versions
    }

    private(set) var tags = [String: [GalleryTag]]()
    private var keys = [String: [LibraryGrouping: Set<String>]]()
    private var buckets = [LibraryGrouping: [String: Set<String>]]()

    mutating func update(_ items: [GalleryCacheItem], changed: Set<String>, fetched: [String: [GalleryTag]]) {
        let removed = Set(keys.keys).subtracting(items.lazy.filter(\.isLibraryBook).map(\.id))
        for id in changed.union(removed) {
            tags[id] = nil
            for (kind, names) in keys.removeValue(forKey: id) ?? [:] {
                for name in names {
                    buckets[kind]?[name]?.remove(id)
                    if buckets[kind]?[name]?.isEmpty == true { buckets[kind]?[name] = nil }
                }
            }
        }
        for item in items where changed.contains(item.id) && item.isLibraryBook {
            tags[item.id] = fetched[item.id]
            for kind in [LibraryGrouping.artist, .language, .tag] {
                let names = kind.values(of: item, tags: fetched[item.id])
                keys[item.id, default: [:]][kind] = names
                for name in names { buckets[kind, default: [:]][name, default: []].insert(item.id) }
            }
        }
    }

    func members(_ kind: LibraryGrouping) -> [String: Set<String>] { buckets[kind] ?? [:] }
}

extension DownloadGroup {
    static let symbols = ["folder", "heart", "star", "books.vertical", "bookmark", "bolt", "moon", "sun.max"]
    static let colors: [Color] = [.blue, .green, .red, .orange, .pink, .indigo, .teal, .gray]
    var color: Color { Self.colors.indices.contains(tint ?? -1) ? Self.colors[tint ?? 0] : .accentColor }
}

struct GroupCollage: View {
    let books: [GalleryCacheItem]
    let cover: String?
    let style: DownloadGroup?

    var body: some View {
        let selected = cover.flatMap { id in books.first { $0.id == id } }
        let covers = selected.map { [$0] } ?? Array(books.prefix(4))
        GeometryReader { proxy in
            let width = proxy.size.width, height = proxy.size.height
            ForEach(Array(covers.enumerated()), id: \.element.id) { index, item in
                let split = covers.count == 4 || (covers.count == 3 && index > 0)
                let right = covers.count == 3 ? index > 0 : index % 2 == 1
                KFImage(item.coverFileURL ?? item.gallery.coverURL)
                    .downsampling(size: .init(width: 400, height: 530))
                    .loadDiskFileSynchronously(false).cancelOnDisappear(true)
                    .cacheMemoryOnly(true).resizable().scaledToFill()
                    .frame(width: covers.count == 1 ? width : (width - 2) / 2,
                           height: split ? (height - 2) / 2 : height)
                    .clipped()
                    .offset(x: right ? (width + 2) / 2 : 0, y: index > 1 ? (height + 2) / 2 : 0)
            }
            if covers.isEmpty {
                Image(systemName: style?.icon ?? "folder").font(.largeTitle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background((style?.color ?? Color.secondary).opacity(0.16))
        .overlay(alignment: .topLeading) {
            if let style {
                Image(systemName: style.pinned == true ? "pin.fill" : style.icon ?? "folder")
                    .foregroundStyle(.white).padding(7).background(style.color, in: .circle).padding(6)
            }
        }
    }
}
