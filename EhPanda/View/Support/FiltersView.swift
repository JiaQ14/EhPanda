//
//  FiltersView.swift
//  EhPanda
//

import SwiftUI

struct FiltersView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Filter
    @State private var resetID = 0
    @State private var saveDefault = false

    let range: FilterRange
    let editingDefault: Bool
    let needsCondition: Bool
    let apply: (Filter) -> Void

    init(_ filter: Filter, range: FilterRange, editingDefault: Bool = false,
         needsCondition: Bool = false, apply: @escaping (Filter) -> Void) {
        _draft = State(initialValue: filter)
        self.range = range
        self.editingDefault = editingDefault
        self.needsCondition = needsCondition
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                FilterSections(filter: $draft, range: range).id(resetID)
                Section {
                    if !editingDefault {
                        Toggle(isOn: $saveDefault) {
                            Label(L10n.Localizable.Refine.remember(range.title), systemImage: "pin")
                        }
                    }
                    Button(L10n.Localizable.FiltersView.Button.resetFilters, systemImage: "arrow.counterclockwise") {
                        draft = Filter()
                        resetID += 1
                    }
                    .disabled(!draft.isActive)
                }
            }
            .navigationTitle(editingDefault ? range.title : L10n.Localizable.FiltersView.Title.filters)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editingDefault ? L10n.Localizable.DownloadGroups.save : L10n.Localizable.Refine.apply) {
                        let value = draft.normalized
                        if editingDefault || !needsCondition || value.isActive { apply(value) }
                        if editingDefault || saveDefault {
                            DatabaseClient.live.updateFilter(value, range: range)
                        }
                        dismiss()
                    }
                    .disabled(!draft.isValid || (needsCondition && !draft.isActive && !saveDefault))
                    .accessibilityIdentifier("filter.apply")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

struct DefaultFiltersView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var editing: FilterRange?
    @State private var defaults = [FilterRange: Filter]()

    var body: some View {
        NavigationStack {
            List(FilterRange.allCases) { range in
                Button {
                    editing = range
                } label: {
                    LabeledContent {
                        HStack {
                            let value = defaults[range] ?? Filter()
                            Text(value.isActive ? value.summary : L10n.Localizable.Refine.any).lineLimit(2)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }
                    } label: {
                        Label(range.title, systemImage: range.symbol)
                    }
                }
                .tint(.primary)
            }
            .navigationTitle(L10n.Localizable.Refine.defaults)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
            }
            .onAppear {
                for range in FilterRange.allCases {
                    defaults[range] = DatabaseClient.live.fetchFilterSynchronously(range: range)
                }
            }
            .sheet(item: $editing) { range in
                FiltersView(defaults[range] ?? Filter(), range: range, editingDefault: true) { defaults[range] = $0 }
            }
        }
    }
}

private struct FilterSections: View {
    @Binding var filter: Filter
    let range: FilterRange
    @FocusState private var bound: Bound?
    @State private var custom: Bool
    @State private var showMore: Bool
    private enum Bound { case lower, upper }
    private static let pageSteps = ["", "20", "50", "100"]
    private typealias Strings = L10n.Localizable.Refine
    private typealias Title = L10n.Localizable.FiltersView.Title

    init(filter: Binding<Filter>, range: FilterRange) {
        _filter = filter
        self.range = range
        let value = filter.wrappedValue
        _custom = State(initialValue: !Self.pageSteps.contains(value.lower) || !value.upper.isEmpty)
        _showMore = State(initialValue: !value.options.isEmpty)
    }

    var body: some View {
        Section {
            FilterCategories(filter: $filter)
        } header: {
            HStack {
                Text(L10n.Localizable.GalleryInfosView.Title.category)
                Spacer()
                Button(Strings.invert) { filter.included = Filter.categories.subtracting(filter.included) }
                    .disabled(filter.included == Filter.categories)
            }
            .textCase(nil)
        }

        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label(Title.minimumRating, systemImage: "star")
                Picker(Title.minimumRating, selection: $filter.minimumRating) {
                    Text(Strings.any).tag(nil as Int?)
                    ForEach(2...5, id: \.self) { number in
                        Text("\(number) ★").tag(Optional(number))
                    }
                }
                .pickerStyle(.segmented)
            }.padding(.vertical, 4)
            pageControls
        } footer: {
            if !filter.validPages {
                Text(Strings.invalidPages).foregroundStyle(.red)
            } else if range != .popular, filter.narrowRange {
                Text(Strings.narrow)
            } else if range == .popular {
                Text(Strings.popularHint)
            }
        }

        if range != .popular {
            Section {
                DisclosureGroup(isExpanded: $showMore) {
                    ForEach(Filter.Option.allCases, id: \.self) { option in
                        Toggle(option.title, isOn: Binding(
                            get: { filter.options.contains(option) },
                            set: { enabled in
                                if enabled { filter.options.insert(option) }
                                else { filter.options.remove(option) }
                            }
                        ))
                    }
                } label: {
                    Label(Strings.more, systemImage: "slider.horizontal.3")
                }
            }
        }
    }

    private var pageControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(Title.pagesRange, systemImage: "doc.on.doc")
            Picker(Title.pagesRange, selection: Binding(
                get: { custom ? "custom" : filter.lower },
                set: { value in
                    if value == "custom" {
                        custom = true
                        bound = .lower
                        return
                    }
                    bound = nil
                    custom = false
                    filter.lower = value
                    filter.upper = ""
                }
            )) {
                ForEach(Self.pageSteps, id: \.self) { value in
                    Text(value.isEmpty ? Strings.any : value + "+").tag(value)
                }
                Image(systemName: "ellipsis").accessibilityLabel(Strings.custom).tag("custom")
            }
            .pickerStyle(.segmented)
            if custom {
                HStack {
                    TextField(Strings.min, text: $filter.lower)
                        .accessibilityLabel(Strings.min).focused($bound, equals: .lower)
                    Text("–").foregroundStyle(.secondary)
                    TextField(Strings.max, text: $filter.upper)
                        .accessibilityLabel(Strings.max).focused($bound, equals: .upper)
                }
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct FilterCategories: View {
    @Binding var filter: Filter
    @ScaledMetric private var cellWidth: CGFloat = 130

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth), spacing: 12)], spacing: 4) {
            choice(L10n.Localizable.Books.all, selected: filter.included == Filter.categories) {
                filter.included = Filter.categories
            }
            ForEach(Category.allFiltersCases) { category in
                let selected = filter.included != Filter.categories && filter.included.contains(category)
                choice(category.value, selected: selected, color: category.color) {
                    filter.toggle(category)
                }
                .contextMenu {
                    Button(L10n.Localizable.Refine.only(category.value), systemImage: "checkmark.circle") {
                        filter.included = [category]
                    }
                    Button(L10n.Localizable.Refine.exclude(category.value), systemImage: "minus.circle") {
                        filter.included = Filter.categories.subtracting([category])
                    }
                }
            }
        }
    }

    private func choice(_ title: String, selected: Bool, color: Color? = nil,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let color { Circle().fill(color).frame(width: 8, height: 8) }
                Text(title).font(.subheadline).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.4))
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(selected ? Color.accentColor.opacity(0.1) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct FilterChip: View {
    let title: String
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.quaternary, in: Capsule())
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Localizable.Refine.remove(title))
    }
}

extension View {
    func galleryFilters(_ filter: Filter, apply: @escaping (Filter) -> Void) -> some View {
        galleryListHeader {
            if filter.isActive {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(filter.criteria, id: \.self) { criterion in
                            FilterChip(title: filter.title(for: criterion)) {
                                var copy = filter
                                copy.remove(criterion)
                                apply(copy)
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

enum SearchEdit: Identifiable {
    case pin(String, SavedGallerySearch)
    case saved(SavedGallerySearch)

    var id: UUID { value.id }
    var value: SavedGallerySearch {
        switch self {
        case .pin(_, let preset), .saved(let preset): preset
        }
    }
}

struct SearchEditView: View {
    let draft: SearchEdit
    let save: (SearchEdit) -> Void
    @State private var value: SavedGallerySearch
    @Environment(\.dismiss) private var dismiss

    init(draft: SearchEdit, save: @escaping (SearchEdit) -> Void) {
        self.draft = draft
        self.save = save
        _value = State(initialValue: draft.value)
    }

    private var canSave: Bool {
        let hasQuery = !TagSuggestionEngine.submittedText(value.query).isEmpty
        if case .pin = draft { return hasQuery }
        return value.filter.isValid && (hasQuery || value.filter.isActive)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.Localizable.QuickSearchView.Title.name, text: $value.name)
                    TextField(L10n.Localizable.SearchView.Title.search, text: $value.query, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                if case .saved = draft {
                    GallerySearchOrderPicker(selection: $value.sort)
                    FilterSections(filter: $value.filter, range: .search)
                }
            }
            .navigationTitle(L10n.Localizable.Beta.manage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        value.query = TagSuggestionEngine.submittedText(value.query)
                        value.filter = value.filter.normalized
                        switch draft {
                        case .pin(let query, _): save(.pin(query, value))
                        case .saved: save(.saved(value))
                        }
                        dismiss()
                    }.disabled(!canSave)
                }
            }
        }
    }
}
