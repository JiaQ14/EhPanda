//
//  TagSuggestion.swift
//  EhPanda
//

struct TagSuggestion: Equatable, Hashable, Identifiable {
    let tag: TagTranslation
    let weight: Float
    let originalKeyword: String

    var id: String {
        tag.namespace.rawValue + ":" + tag.key
    }
}
