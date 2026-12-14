//
//  EhTagTranslationDatabaseModel.swift
//  EhPanda
//

import Foundation

struct EhTagTranslationDatabaseResponse: Codable {
    struct Item: Codable {
        let name: String
        var intro: String?
        var links: String?
    }

    struct Model: Codable {
        let namespace: String
        let data: [String: Item]

        var tagTranslations: [TagTranslation] {
            guard let namespace = TagNamespace(rawValue: namespace) else { return .init() }
            return data.map {
                .init(
                    namespace: namespace, key: $0, value: $1.name,
                    description: $1.intro, linksString: $1.links
                )
            }
        }
    }

    let data: [Model]

    var tagTranslations: [String: TagTranslation] {
        // Custom files may split a namespace across sections. The last definition wins.
        var translations = [String: TagTranslation]()
        for section in data {
            for entry in section.tagTranslations where !entry.key.isEmpty {
                translations[entry.namespace.rawValue + entry.key] = entry
            }
        }
        return translations
    }
}
