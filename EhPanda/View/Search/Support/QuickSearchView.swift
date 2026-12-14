//
//  QuickSearchView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct QuickSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable private var store: StoreOf<QuickSearchReducer>
    private let searchAction: (String) -> Void
    private let openSaved: ((SavedGallerySearch) -> Void)?
    @SearchFavoritesStorage private var favorites
    @State private var edit: SearchEdit?

    private var hasPresets: Bool {
        !favorites.pinned.isEmpty || !favorites.searches.isEmpty
    }

    @FocusState private var focusedField: QuickSearchReducer.FocusField?

    init(store: StoreOf<QuickSearchReducer>, openSaved: ((SavedGallerySearch) -> Void)? = nil,
         searchAction: @escaping (String) -> Void) {
        self.openSaved = openSaved
        self.store = store
        self.searchAction = searchAction
    }

    var body: some View {
        NavigationStack {
            ZStack {
                List {
                    savedSections
                    Section(L10n.Localizable.SearchView.Section.Title.quickSearch) {
                        ForEach(store.quickSearchWords) { word in
                            Button {
                                searchAction(word.content)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    if !word.name.isEmpty {
                                        Text(word.name).font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                                    }
                                    Text(word.content).fontWeight(.medium).font(.title3).lineLimit(2)
                                }
                                .tint(.primary)
                            }
                            .swipeActions(edge: .trailing) {
                                Button {
                                    store.send(.setNavigation(.deleteWord(word)))
                                } label: {
                                    Image(systemSymbol: .trash)
                                }
                                .tint(.red)
                                Button {
                                    store.send(.setEditingWord(word))
                                    store.send(.setNavigation(.editWord))
                                } label: {
                                    Image(systemSymbol: .squareAndPencil)
                                }
                            }
                            .withArrow(isVisible: !store.isListEditing).padding(5)
                            .confirmationDialog(
                                message: L10n.Localizable.ConfirmationDialog.Title.delete,
                                unwrapping: $store.route,
                                case: \.deleteWord,
                                matching: word
                            ) { route in
                                Button(L10n.Localizable.ConfirmationDialog.Button.delete, role: .destructive) {
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                        store.send(.deleteWord(route))
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            store.send(.deleteWordWithOffsets(offsets))
                        }
                        .onMove { source, destination in
                            store.send(.moveWord(source, destination))
                        }
                    }
                }
                LoadingView().opacity(
                    store.loadingState == .loading
                    && !hasPresets && store.quickSearchWords.isEmpty ? 1 : 0
                )
                ErrorView(error: .notFound)
                .opacity(
                    store.loadingState != .loading
                    && !hasPresets && store.quickSearchWords.isEmpty ? 1 : 0
                )
            }
            .synchronize($store.focusedField, $focusedField)
            .environment(\.editMode, $store.listEditMode)
            .animation(.default, value: store.quickSearchWords)
            .animation(.default, value: store.listEditMode)
            .onAppear {
                if store.quickSearchWords.isEmpty {
                    store.send(.fetchQuickSearchWords)
                }
            }
            .toolbar(content: toolbar)
            .background(navigationLinks)
            .navigationTitle(L10n.Localizable.Beta.manage)
            .sheet(item: $edit) { edit in
                SearchEditView(draft: edit) { entry in
                    switch entry {
                    case .pin(let original, let value):
                        favorites.updatePin(original, query: value.query, title: value.name)
                    case .saved(let value):
                        if let index = favorites.searches.firstIndex(where: { $0.id == value.id }) {
                            favorites.searches[index] = value
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private var savedSections: some View {
        let snapshot = favorites
        if !snapshot.pinned.isEmpty {
            Section(L10n.Localizable.Beta.pinned) {
                ForEach(snapshot.pinned, id: \.self) { query in
                    Button { searchAction(query) } label: {
                        Label(snapshot.aliases?[query] ?? query, systemImage: "pin.fill")
                    }
                    .swipeActions {
                        Button(role: .destructive) { favorites.togglePin(query) } label: {
                            Image(systemName: "pin.slash")
                        }
                        Button {
                            edit = .pin(query, .init(query: query, filter: .init(), sort: .site,
                                                     name: snapshot.aliases?[query] ?? ""))
                        } label: { Image(systemName: "pencil") }.tint(.blue)
                    }
                }
                .onMove { favorites.pinned.move(fromOffsets: $0, toOffset: $1) }
            }
        }
        if !snapshot.searches.isEmpty {
            Section(L10n.Localizable.Beta.saved) {
                ForEach(snapshot.searches) { preset in
                    Button {
                        if let openSaved { openSaved(preset) } else { searchAction(preset.query) }
                    } label: {
                        VStack(alignment: .leading) {
                            Label(preset.title, systemImage: "bookmark")
                            Text(preset.query + " · " + preset.sort.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { favorites.searches.removeAll { $0.id == preset.id } } label: {
                            Image(systemName: "trash")
                        }
                        Button { edit = .saved(preset) } label: { Image(systemName: "pencil") }.tint(.blue)
                    }
                }
                .onMove { favorites.searches.move(fromOffsets: $0, toOffset: $1) }
            }
        }
    }

    private func onTextFieldSubmitted() {
        switch focusedField {
        case .name:
            focusedField = .content
        default:
            focusedField = nil
        }
    }

    @ToolbarContentBuilder
    private func toolbar() -> some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) { dismiss() }
        }
        CustomToolbarItem {
            Button {
                store.send(.setEditingWord(.empty))
                store.send(.setNavigation(.newWord))
            } label: {
                Label(L10n.Localizable.QuickSearchView.Title.newWord, systemSymbol: .plus)
            }
            Button {
                store.send(.toggleListEditing)
            } label: {
                Label(
                    store.isListEditing
                        ? L10n.Localizable.EhSettingView.ToolbarItem.Button.done
                        : L10n.Localizable.QuickSearchView.Title.editWord,
                    systemSymbol: store.isListEditing ? .checkmark : .pencil
                )
            }
        }
    }
    @ViewBuilder private var navigationLinks: some View {
        NavigationLink(unwrapping: $store.route, case: \.newWord) { _ in
            EditWordView(
                title: L10n.Localizable.QuickSearchView.Title.newWord,
                word: $store.editingWord,
                focusedField: $focusedField,
                submitAction: onTextFieldSubmitted,
                confirmAction: {
                    store.send(.appendWord)
                    store.send(.setNavigation(nil))
                }
            )
        }
        NavigationLink(unwrapping: $store.route, case: \.editWord) { _ in
            EditWordView(
                title: L10n.Localizable.QuickSearchView.Title.editWord,
                word: $store.editingWord,
                focusedField: $focusedField,
                submitAction: onTextFieldSubmitted,
                confirmAction: {
                    store.send(.editWord)
                    store.send(.setNavigation(nil))
                }
            )
        }
    }
}

extension QuickSearchView {
    // MARK: EditWordView
    struct EditWordView: View {
        private let title: String
        @Binding private var word: QuickSearchWord
        private let focusedField: FocusState<QuickSearchReducer.FocusField?>.Binding
        private let submitAction: () -> Void
        private let confirmAction: () -> Void

        init(
            title: String, word: Binding<QuickSearchWord>,
            focusedField: FocusState<QuickSearchReducer.FocusField?>.Binding,
            submitAction: @escaping () -> Void, confirmAction: @escaping () -> Void
        ) {
            self.title = title
            _word = word
            self.focusedField = focusedField
            self.submitAction = submitAction
            self.confirmAction = confirmAction
        }

        var body: some View {
            Form {
                Section(L10n.Localizable.QuickSearchView.Title.name) {
                    TextField(L10n.Localizable.QuickSearchView.Placeholder.optional, text: $word.name)
                        .submitLabel(.next).focused(focusedField, equals: .name)
                }
                Section(L10n.Localizable.QuickSearchView.Title.content) {
                    TextEditor(text: $word.content)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                        .focused(focusedField, equals: .content)
                }
            }
            .toolbar(content: toolbar)
            .onSubmit(of: .text, submitAction)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }

        private func toolbar() -> some ToolbarContent {
            CustomToolbarItem {
                Button(role: .confirm, action: confirmAction)
            }
        }
    }
}

struct QuickSearchView_Previews: PreviewProvider {
    static var previews: some View {
        QuickSearchView(
            store: .init(initialState: .init(), reducer: QuickSearchReducer.init),
            searchAction: { _ in }
        )
    }
}
