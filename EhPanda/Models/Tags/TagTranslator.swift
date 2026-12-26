//
//  TagTranslator.swift
//  EhPanda
//

import Foundation
import os

struct TagTranslator: Codable, Equatable {
    static let didChange = Notification.Name("EhPanda.tagTranslatorChanged")

    struct RenderRevision: Equatable, Hashable {
        let languageCode: String?
        let hasCustomTranslations: Bool
        let updatedDate: Date
        let translationsCount: Int
    }

    var language: TranslatableLanguage?
    var hasCustomTranslations = false
    var updatedDate: Date = .distantPast
    var translations = [String: TagTranslation]()

    var renderRevision: RenderRevision {
        .init(
            languageCode: language?.languageCode,
            hasCustomTranslations: hasCustomTranslations,
            updatedDate: updatedDate,
            translationsCount: translations.count
        )
    }

    func lookup(word: String, returnOriginal: Bool) -> (String, TagTranslation?) {
        guard !returnOriginal else { return (word, nil) }
        let (prefix, name) = word.stringsBesideColon
        let key = prefix.map { $0 + name } ?? name
        guard let translation = translations[key] else { return (word, nil) }
        let value = translation.cachedDisplayValue
        return (prefix.map { $0 + ":" + value } ?? value, translation)
    }
}

extension TagTranslation {
    // Rotate two small batches so eviction never empties the entire cache.
    private static let displayValues = OSAllocatedUnfairLock(
        initialState: (current: [Data: String](), previous: [Data: String]())
    )

    var cachedDisplayValue: String {
        // Revisions and tag keys can be reused. Only the exact Markdown bytes determine the text.
        guard value.utf8.count <= 1024 else { return displayValue }
        let key = Data(value.utf8)
        if let cached = Self.displayValues.withLock({ $0.current[key] ?? $0.previous[key] }) { return cached }

        // Parse outside the lock; racing misses can safely compute the same text.
        let result = displayValue
        Self.displayValues.withLock { cache in
            if cache.current.count == 256 {
                cache.previous = cache.current
                cache.current = [:]
            }
            cache.current[key] = result
        }
        return result
    }
}

extension TagTranslator: CustomStringConvertible {
    var description: String {
        let params = String(describing: [
            "language": language as Any,
            "updatedDate": updatedDate,
            "translationsCount": translations.count,
            "hasCustomTranslations": hasCustomTranslations
        ])
        return "TagTranslator(\(params))"
    }
}
