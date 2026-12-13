//
//  TagSuggestionView.swift
//  EhPanda
//

import SwiftUI
import Kingfisher

// MARK: TagSuggestionOverlay
struct TagSuggestionOverlay: View {
    @Binding private var keyword: String
    private let translations: [String: TagTranslation]
    private let showsImages: Bool
    private let isEnabled: Bool
    private let isPresented: Bool
    private let maximumCount: Int?

    @State private var suggestions = [TagSuggestion]()

    init(
        keyword: Binding<String>,
        translations: [String: TagTranslation],
        showsImages: Bool,
        isEnabled: Bool,
        isPresented: Bool,
        maximumCount: Int? = nil
    ) {
        _keyword = keyword
        self.translations = translations
        self.showsImages = showsImages
        self.isEnabled = isEnabled
        self.isPresented = isPresented
        self.maximumCount = maximumCount
    }

    private var showsSuggestions: Bool {
        isEnabled && isPresented && !suggestions.isEmpty
    }

    var body: some View {
        ZStack(alignment: .top) {
            if showsSuggestions {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(suggestions) { suggestion in
                            PlainSuggestionCell(
                                suggestion: suggestion,
                                showsImages: showsImages,
                                action: { keyword = TagSuggestionEngine.completing(keyword, with: suggestion) }
                            )
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.top, 8)
                }
                .background(Color(.systemBackground))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(showsSuggestions)
        .onAppear(perform: analyze)
        .onChange(of: keyword) {
            analyze()
        }
        .onChange(of: translations.count) {
            analyze()
        }
        .onChange(of: isEnabled) {
            analyze()
        }
    }

    private func analyze() {
        guard isEnabled else {
            suggestions = []
            return
        }
        suggestions = TagSuggestionEngine.suggestions(
            for: keyword,
            translations: translations,
            maximumCount: maximumCount
        )
    }
}

extension View {
    func gallerySearch(
        text: Binding<String>,
        isPresented: Binding<Bool>,
        tagTranslator: TagTranslator,
        setting: Setting,
        prompt: Text? = nil
    ) -> some View {
        modifier(GallerySearchModifier(
            text: text, isPresented: isPresented,
            tagTranslator: tagTranslator, setting: setting, prompt: prompt
        ))
    }
}

private struct GallerySearchModifier: ViewModifier {
    @Binding var text: String
    @Binding var isPresented: Bool
    @FocusState private var isFocused: Bool
    let tagTranslator: TagTranslator
    let setting: Setting
    let prompt: Text?

    func body(content: Content) -> some View {
        content.searchable(
            text: Binding(
                get: { text },
                set: { text = TagSuggestionEngine.normalizedText($0) }
            ),
            isPresented: $isPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: prompt
        )
        // Floating iPad tabs must not inherit Home's large-title height during search.
        .navigationBarTitleDisplayMode(DeviceUtil.isPad ? .inline : .automatic)
        .searchFocused($isFocused)
        .onChange(of: isFocused) { _, focused in
            if focused {
                text = TagSuggestionEngine.textForContinuedEditing(text)
            }
        }
        .overlay {
            TagSuggestionOverlay(
                keyword: $text,
                translations: tagTranslator.translations,
                showsImages: setting.showsImagesInTags,
                isEnabled: setting.showsTagsSearchSuggestion,
                isPresented: isFocused,
                maximumCount: 5
            )
        }
    }
}

// MARK: PlainSuggestionCell
private struct PlainSuggestionCell: View {
    private let suggestion: TagSuggestion
    private let showsImages: Bool
    private let action: () -> Void

    init(
        suggestion: TagSuggestion,
        showsImages: Bool,
        action: @escaping () -> Void
    ) {
        self.suggestion = suggestion
        self.showsImages = showsImages
        self.action = action
    }

    private var displayValue: String {
        let value = suggestion.tag.displayValue
        return showsImages ? value : value.emojisRipped
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "tag.fill")
                    .font(.callout)
                    .foregroundStyle(.tint)
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: suggestion.tag.searchKeyword)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)

                    HStack(spacing: 3) {
                        Text(verbatim: displayValue)
                            .lineLimit(1)

                        if let imageURL = suggestion.tag.valueImageURL, showsImages {
                            KFImage(imageURL)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 14, height: 14)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.left")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text(verbatim: suggestion.tag.searchKeyword + ", " + displayValue)
        )
    }
}

// MARK: TagSuggestionEngine
enum TagSuggestionEngine {
    static func normalizedText(_ text: String) -> String {
        let text = text.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "：", with: ":")
        var result = ""
        var isQuoted = false
        var needsSeparator = false
        for character in text {
            if needsSeparator && !character.isWhitespace {
                result.append(" ")
            }
            needsSeparator = false
            result.append(character)
            if character == "\"" {
                isQuoted.toggle()
                needsSeparator = !isQuoted
            } else if character == "$" && !isQuoted {
                needsSeparator = true
            }
        }
        return result
    }

    static func submittedText(_ text: String) -> String {
        normalizedText(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func textForContinuedEditing(_ text: String) -> String {
        let text = normalizedText(text)
        guard let last = text.last, !last.isWhitespace,
              text.filter({ $0 == "\"" }).count.isMultiple(of: 2),
              let token = GalleryLocalSearchMatcher.tokens(in: text).last
        else { return text }
        let namespace = token.split(separator: ":", maxSplits: 1).first.map(String.init)
        let hasNamespace = TagNamespace.abbreviations.contains {
            $0.key.caseInsensitiveEqualsTo(namespace ?? "")
                || $0.value.caseInsensitiveEqualsTo(namespace ?? "")
        }
        return last == "$" || last == "\"" || (last != ":" && token.contains(":") && hasNamespace)
            ? text + " " : text
    }

    static func suggestions(
        for text: String,
        translations: [String: TagTranslation],
        maximumCount: Int? = nil
    ) -> [TagSuggestion] {
        let text = normalizedText(text)
        guard maximumCount.map({ $0 > 0 }) ?? true else { return [] }
        guard let regex = Defaults.Regex.tagSuggestion else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let keywords: [String] = regex.matches(in: text, range: range)
            .compactMap {
                if let range = Range($0.range, in: text) {
                    return .init(text[range])
                } else {
                    return nil
                }
            }
        guard !keywords.isEmpty else { return [] }

        var result = [TagSuggestion]()
        var existingWords = Set<String>()
        let lastCompletedTagIndex = keywords.lastIndex(where: { ["\"", "$"].contains($0.last) })
        let startIndex = lastCompletedTagIndex.map { $0 + 1 } ?? 0
        guard startIndex < keywords.count else { return [] }

        for index in startIndex..<keywords.count {
            let keywordList = keywords[index...]
            if !keywordList.isEmpty {
                let keyword = keywordList.joined(separator: " ")
                rankedSuggestions(
                    translations: translations,
                    keyword: keyword,
                    maximumCount: maximumCount
                ).forEach {
                    if !existingWords.contains($0.tag.searchKeyword) {
                        existingWords.insert($0.tag.searchKeyword)
                        result.append($0)
                    }
                }
            }
            if let maximumCount, result.count >= maximumCount {
                return Array(result.prefix(maximumCount))
            }
        }
        return result
    }

    static func completing(
        _ keyword: String,
        with suggestion: TagSuggestion
    ) -> String {
        let text = submittedText(keyword)
        guard text.hasSuffix(suggestion.originalKeyword) else { return keyword }
        let prefix = submittedText(String(text.dropLast(suggestion.originalKeyword.count)))
        return (prefix.isEmpty ? "" : prefix + " ") + suggestion.tag.searchKeyword + " "
    }

    private static func rankedSuggestions(
        translations: [String: TagTranslation],
        keyword: String,
        maximumCount: Int?
    ) -> [TagSuggestion] {
        let originalKeyword = keyword
        var keyword = keyword
        var namespace: String?
        let namespaceAbbreviations = TagNamespace.abbreviations

        if let colon = keyword.firstIndex(of: ":") {
            let key = String(keyword[keyword.startIndex..<colon])
            if let index = namespaceAbbreviations.firstIndex(where: {
                $0.caseInsensitiveEqualsTo(key) || $1.caseInsensitiveEqualsTo(key)
            }) {
                namespace = namespaceAbbreviations[index].key
                keyword = .init(keyword[keyword.index(colon, offsetBy: 1)..<keyword.endIndex])
            }
        }

        let candidates = translations.values.lazy.filter {
            namespace == nil || $0.namespace.rawValue == namespace
        }
        if namespace != nil && keyword.isEmpty {
            let suggestions = candidates
                .map {
                    .init(
                        tag: $0, weight: 0, keyRange: nil, valueRange: nil,
                        originalKeyword: originalKeyword, matchesNamespace: true
                    )
                }
                .sorted(by: areInIncreasingRank)
            return maximumCount.map { Array(suggestions.prefix($0)) } ?? suggestions
        } else {
            var suggestions = [TagSuggestion]()
            for translation in candidates {
                let suggestion = translation.getSuggestion(
                    keyword: keyword,
                    originalKeyword: originalKeyword,
                    matchesNamespace: namespace != nil
                )
                guard suggestion.weight > 0 else { continue }
                suggestions.append(suggestion)
                if let maximumCount {
                    suggestions.sort(by: areInIncreasingRank)
                    if suggestions.count > maximumCount {
                        suggestions.removeLast()
                    }
                }
            }
            if maximumCount == nil {
                suggestions.sort(by: areInIncreasingRank)
            }
            return suggestions
        }
    }

    private static func areInIncreasingRank(
        _ lhs: TagSuggestion,
        _ rhs: TagSuggestion
    ) -> Bool {
        if lhs.weight != rhs.weight {
            return lhs.weight > rhs.weight
        }
        return lhs.tag.searchKeyword.localizedStandardCompare(
            rhs.tag.searchKeyword
        ) == .orderedAscending
    }
}

enum GalleryLocalSearchMatcher {
    static func matches(
        gallery: Gallery,
        query: String,
        additionalText: [String] = []
    ) -> Bool {
        let normalizedQuery = TagSuggestionEngine.normalizedText(query)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return true }

        let textValues = additionalText
            + [gallery.title, gallery.uploader].compactMap { $0 }
        let tagKeywords = tagSearchKeywords(for: gallery)
        return tokens(in: normalizedQuery).allSatisfy { token in
            if isCompletedTag(token) {
                return tagKeywords.contains(token.lowercased())
            }

            let text = token.trimmingCharacters(
                in: CharacterSet(charactersIn: "\"")
            )
            return textValues.contains {
                $0.localizedCaseInsensitiveContains(text)
            }
        }
    }

    static func tokens(in query: String) -> [String] {
        guard let regex = Defaults.Regex.tagSuggestion else { return [] }
        let range = NSRange(query.startIndex..<query.endIndex, in: query)
        return regex.matches(in: query, range: range).compactMap {
            Range($0.range, in: query).map { String(query[$0]) }
        }
    }

    private static func isCompletedTag(_ token: String) -> Bool {
        token.hasSuffix("$") || token.hasSuffix("$\"")
    }

    private static func tagSearchKeywords(for gallery: Gallery) -> Set<String> {
        Set(gallery.tags.flatMap { tag in
            tag.contents.flatMap { content -> [String] in
                let value = content.text.contains(" ")
                    ? "\"\(content.text)$\""
                    : "\(content.text)$"
                var namespaces = [tag.rawNamespace]
                if let abbreviation = tag.namespace?.abbreviation {
                    namespaces.append(abbreviation)
                }
                var keywords = namespaces.map { "\($0):\(value)" }
                if tag.namespace == .temp {
                    keywords.append(value)
                }
                return keywords.map { $0.lowercased() }
            }
        })
    }
}
