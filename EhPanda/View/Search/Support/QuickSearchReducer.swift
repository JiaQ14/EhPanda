//
//  QuickSearchReducer.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

// Another sheet can have a newer list. Persist the user's edit, not this sheet's snapshot.
enum QuickSearchChange: Equatable {
    case append(QuickSearchWord)
    case edit(before: QuickSearchWord, after: QuickSearchWord)
    case remove(Set<UUID>)
    case move(Set<UUID>, before: UUID?)

    func applying(to words: [QuickSearchWord]) -> [QuickSearchWord] {
        var result = words
        switch self {
        case .append(let word):
            guard !words.contains(where: { $0.id == word.id }) else { return words }
            result.append(word)
        case .edit(let before, let after):
            guard let index = words.firstIndex(where: { $0.id == before.id }) else { return words }
            if before.name != after.name { result[index].name = after.name }
            if before.content != after.content { result[index].content = after.content }
        case .remove(let ids):
            result.removeAll { ids.contains($0.id) }
        case .move(let selected, let anchor):
            let moving = words.filter { selected.contains($0.id) }
            guard !moving.isEmpty else { return words }
            result.removeAll { selected.contains($0.id) }
            if let anchor {
                guard let index = result.firstIndex(where: { $0.id == anchor }) else { return words }
                result.insert(contentsOf: moving, at: index)
            } else {
                result.append(contentsOf: moving)
            }
        }
        return result
    }
}

@Reducer
struct QuickSearchReducer {
    @CasePathable
    enum Route: Equatable {
        case newWord
        case editWord
        case deleteWord(QuickSearchWord)
    }

    enum FocusField {
        case name
        case content
    }

    @ObservableState
    struct State: Equatable {
        var cancellationScope = UUID()
        var route: Route?
        var focusedField: FocusField?
        var editingWord: QuickSearchWord = .empty
        var listEditMode: EditMode = .inactive
        var isListEditing: Bool {
            get { listEditMode == .active }
            set { listEditMode = newValue ? .active : .inactive }
        }

        var loadingState: LoadingState = .idle
        var quickSearchWords = [QuickSearchWord]()

        mutating func apply(_ change: QuickSearchChange) -> Effect<Action> {
            guard loadingState != .loading else { return .none }
            let updated = change.applying(to: quickSearchWords)
            guard updated != quickSearchWords else { return .none }
            quickSearchWords = updated
            return .send(.syncQuickSearchWords(change))
        }
    }

    enum Action: BindableAction, Equatable {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearSubStates

        case syncQuickSearchWords(QuickSearchChange)

        case toggleListEditing
        case setEditingWord(QuickSearchWord)

        case appendWord
        case editWord
        case deleteWord(QuickSearchWord)
        case deleteWordWithOffsets(IndexSet)
        case moveWord(IndexSet, Int)

        case teardown
        case fetchQuickSearchWords
        case fetchQuickSearchWordsDone([QuickSearchWord], scope: UUID)
    }

    @Dependency(\.databaseClient) private var databaseClient

    var body: some Reducer<State, Action> {
        BindingReducer()
            .onChange(of: \.route) { _, newValue in
                Reduce({ _, _ in newValue == nil ? .send(.clearSubStates) : .none })
            }

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .setNavigation(let route):
                state.route = route
                return route == nil ? .send(.clearSubStates) : .none

            case .clearSubStates:
                state.focusedField = nil
                state.editingWord = .empty
                return .none

            case .syncQuickSearchWords(let change):
                return .run { @MainActor _ in
                    databaseClient.changeQuickSearchWords(change)
                }

            case .toggleListEditing:
                state.isListEditing.toggle()
                return .none

            case .setEditingWord(let word):
                state.editingWord = word
                return .none

            case .appendWord:
                return state.apply(.append(state.editingWord))

            case .editWord:
                guard let old = state.quickSearchWords.first(where: { $0.id == state.editingWord.id })
                else { return .none }
                return state.apply(.edit(before: old, after: state.editingWord))

            case .deleteWord(let word):
                if case .deleteWord(let pending) = state.route, pending.id == word.id {
                    state.route = nil
                }
                return state.apply(.remove([word.id]))

            case .deleteWordWithOffsets(let offsets):
                let words = state.quickSearchWords
                guard let last = offsets.last, last < words.count else { return .none }
                return state.apply(.remove(Set(offsets.map { words[$0].id })))

            case .moveWord(let source, let destination):
                let words = state.quickSearchWords
                guard let last = source.last, last < words.count, (0...words.count).contains(destination)
                else { return .none }
                let anchor = (destination..<words.count).first { !source.contains($0) }
                return state.apply(.move(Set(source.map { words[$0].id }), before: anchor.map { words[$0].id }))

            case .teardown:
                let scope = state.cancellationScope
                state.cancellationScope = UUID()
                state.loadingState = .idle
                return .cancel(id: scope)

            case .fetchQuickSearchWords:
                guard state.loadingState != .loading else { return .none }
                let scope = state.cancellationScope
                state.loadingState = .loading
                return .run { @MainActor send in
                    send(.fetchQuickSearchWordsDone(databaseClient.fetchQuickSearchWords(), scope: scope))
                }.cancellable(id: scope)

            case .fetchQuickSearchWordsDone(let words, let scope):
                guard state.cancellationScope == scope, state.loadingState == .loading else { return .none }
                state.loadingState = .idle
                state.quickSearchWords = words
                return .none
            }
        }
    }
}
