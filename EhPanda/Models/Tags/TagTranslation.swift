//
//  TagTranslation.swift
//  EhPanda
//

import OpenCC
import Foundation
import os

struct TagTranslation: Codable, Equatable, Hashable {
    let namespace: TagNamespace
    let key: String
    let value: String
    var description: String?
    var linksString: String?

    var displayValue: String { valuePlainText ?? value }
    var valuePlainText: String? { label.text }
    var valueImageURL: URL? { label.imageURL }

    // The key must survive dictionary replacement and distinguish canonically
    // equivalent strings with different UTF-8. Never retain descriptions or keys.
    private static let labels = OSAllocatedUnfairLock(
        initialState: (current: [Data: MarkdownUtil.Label](), previous: [Data: MarkdownUtil.Label]())
    )

    private var label: MarkdownUtil.Label {
        guard value.utf8.count <= 1024 else { return MarkdownUtil.label(markdown: value) }
        let key = Data(value.utf8)
        if let hit = Self.labels.withLock({ $0.current[key] ?? $0.previous[key] }) { return hit }
        let parsed = MarkdownUtil.label(markdown: value)
        Self.labels.withLock { cache in
            if cache.current.count == 256 {
                cache.previous = cache.current
                cache.current = [:]
            }
            cache.current[key] = parsed
        }
        return parsed
    }

    var descriptionPlainText: String? {
        if let description = description {
            return MarkdownUtil.parseTexts(markdown: description.replacingOccurrences(of: "`", with: " ")).joined()
        }
        return nil
    }
    var descriptionImageURLs: [URL] {
        if let description = description {
            return MarkdownUtil.parseImages(markdown: description)
        }
        return .init()
    }
    var links: [URL] {
        if let linksString = linksString {
            return MarkdownUtil.parseLinks(markdown: linksString)
        }
        return .init()
    }

    var searchKeyword: String {
        [namespace.abbreviation ?? namespace.rawValue, ":",
         key.contains(" ") ? "\"\(key)$\"" : "\(key)$"].joined()
    }

    func getSuggestion(keyword: String, originalKeyword: String) -> TagSuggestion {
        func getWeight(value: String, range: Range<String.Index>) -> Float {
            namespace.weight * .init(keyword.count + 1) / .init(value.count)
            * (range.lowerBound == value.startIndex ? 2.0 : 1.0)
        }

        var weight: Float = .zero
        let keyRange = key.range(of: keyword, options: .caseInsensitive)
        let valueRange = value.range(of: keyword, options: .caseInsensitive)
        if let range = keyRange { weight += getWeight(value: key, range: range) }
        if let range = valueRange { weight += getWeight(value: value, range: range) }
        return .init(tag: self, weight: weight, originalKeyword: originalKeyword)
    }
}

extension Dictionary where Value == TagTranslation {
    var chtConverted: Self {
        func customConversion(text: String) -> String {
            switch text {
            case "full color":
                return "全彩"
            default:
                return text
            }
        }

        guard let preferredLanguage = Locale.preferredLanguages.first else { return self }

        var options: ChineseConverter.Options = [.traditionalize]
        if preferredLanguage.contains("HK") {
            options = [.traditionalize, .hkStandard]
        } else if preferredLanguage.contains("TW") {
            options = [.traditionalize, .twStandard, .twIdiom]
        }

        guard let converter = try? ChineseConverter(options: options) else { return self }
        var dictionary = self
        dictionary.forEach { (key, value) in
            dictionary[key] = TagTranslation(
                namespace: value.namespace, key: value.key,
                value: customConversion(text: converter.convert(value.value)),
                description: value.description, linksString: value.linksString
            )
        }
        return dictionary
    }
}
