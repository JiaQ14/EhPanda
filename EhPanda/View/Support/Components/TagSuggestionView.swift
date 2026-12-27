//
//  TagSuggestionView.swift
//  EhPanda
//

import SwiftUI
import Kingfisher

struct QueryTag: Identifiable, Equatable {
    let id: Int
    let value: String
    let source: String

    static func parse(_ text: String) -> [Self] {
        GalleryLocalSearchMatcher.tokens(in: text).enumerated().compactMap { index, token in
            let parts = SearchTerm(token)
            guard parts.isTag, !parts.text.isEmpty,
                  token.filter({ $0 == "\"" }).count.isMultiple(of: 2) else { return nil }
            return Self(id: index, value: token, source: text)
        }
    }

    func formatted(_ translations: [String: TagTranslation]) -> String {
        let term = SearchTerm(value)
        let category = term.namespace?.value ?? L10n.Localizable.Books.tags
        let key = (term.namespace?.rawValue ?? "") + term.text.lowercased()
        let display = translations[key]?.displayValue
        let name = display.map { $0 + " · " + term.text } ?? term.text
        let sign = term.excluded ? L10n.Localizable.Beta.exclude + " · " : ""
        return sign + category + ": " + name + (term.exact ? " =" : "")
    }

    func adjusted(excluded: Bool? = nil, exact: Bool? = nil) -> String {
        let term = SearchTerm(value)
        let quoted = term.text.contains(" ")
        let body = term.text + ((exact ?? term.exact) ? "$" : "")
        let prefix = term.prefix.isEmpty ? "" : term.prefix + ":"
        return ((excluded ?? term.excluded) ? "-" : "") + prefix + (quoted ? "\"\(body)\"" : body)
    }

    func replacing(in current: String, with value: String) -> String {
        guard current == source else { return current }
        var words = GalleryLocalSearchMatcher.tokens(in: current)
        guard words.indices.contains(id) else { return current }
        words[id] = TagSuggestionEngine.submittedText(value)
        let text = words.filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? "" : text + " "
    }
}

// MARK: TagSuggestionOverlay
struct TagSuggestionOverlay: View {
    @Binding private var keyword: String
    private let translator: TagTranslator

    private struct SuggestionQuery: Equatable {
        let text: String
        let revision: TagTranslator.RenderRevision
    }

    private var query: SuggestionQuery? {
        guard isEnabled, isPresented, !raw, !keyword.isEmpty else { return nil }
        return .init(text: keyword, revision: translator.renderRevision)
    }
    private let showsImages: Bool
    private let isEnabled: Bool
    private let isPresented: Bool
    private let maximumCount: Int?

    @State private var suggestions = [TagSuggestion]()
    @State private var editing: QueryTag?
    @AppStorage("search.rawSyntax") private var raw = false
    @State private var draft = ""

    init(
        keyword: Binding<String>,
        translator: TagTranslator,
        showsImages: Bool,
        isEnabled: Bool,
        isPresented: Bool,
        maximumCount: Int? = nil
    ) {
        _keyword = keyword
        self.translator = translator
        self.showsImages = showsImages
        self.isEnabled = isEnabled
        self.isPresented = isPresented
        self.maximumCount = maximumCount
    }

    private var showsSuggestions: Bool {
        !raw && isEnabled && isPresented && !suggestions.isEmpty
    }

    var body: some View {
        let tokens = isPresented ? QueryTag.parse(keyword) : []
        VStack(spacing: 0) {
            if !tokens.isEmpty || (isPresented && !keyword.isEmpty && raw) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        Button { raw.toggle() } label: {
                            Image(systemName: raw ? "tag" : "chevron.left.forwardslash.chevron.right")
                                .frame(width: 40, height: 40)
                        }.accessibilityLabel(raw ? L10n.Localizable.Books.tags : L10n.Localizable.Beta.syntax)
                        ForEach(raw ? [] : tokens) { token in
                            HStack(spacing: 8) {
                                Button {
                                    draft = token.value
                                    editing = token
                                } label: {
                                    Text(verbatim: token.formatted(translator.translations)).lineLimit(1)
                                }
                                Button {
                                    keyword = token.replacing(in: keyword, with: "")
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel(L10n.Localizable.ConfirmationDialog.Button.delete)
                                }
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).frame(minHeight: 38)
                            .background(.tint.opacity(0.1), in: Capsule())
                            .contextMenu {
                                Button(L10n.Localizable.Beta.include, systemImage: "plus") {
                                    keyword = token.replacing(in: keyword, with: token.adjusted(excluded: false))
                                }
                                Button(L10n.Localizable.Beta.exclude, systemImage: "minus") {
                                    keyword = token.replacing(in: keyword, with: token.adjusted(excluded: true))
                                }
                                Toggle(L10n.Localizable.Beta.exact, isOn: Binding(
                                    get: { SearchTerm(token.value).exact },
                                    set: { keyword = token.replacing(in: keyword, with: token.adjusted(exact: $0)) }
                                ))
                                Button(L10n.Localizable.Beta.syntax, systemImage: "chevron.left.forwardslash.chevron.right") {
                                    raw = true
                                }
                            }
                        }
                    }
                    .padding(.horizontal).padding(.vertical, 5)
                }
                .background(.regularMaterial)
            }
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
        .allowsHitTesting(showsSuggestions || !tokens.isEmpty || (raw && isPresented && !keyword.isEmpty))
        .alert(L10n.Localizable.Beta.editTag, isPresented: Binding(
            get: { editing != nil }, set: { if !$0 { editing = nil } }
        ), presenting: editing) { token in
            TextField(L10n.Localizable.Books.tags, text: $draft)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            Button(L10n.Localizable.DownloadGroups.save) {
                keyword = token.replacing(in: keyword, with: draft)
            }
            Button(role: .cancel) {}
        }
        .task(id: query) {
            suggestions = []
            guard let query else { return }
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            let result = await TagSuggestionEngine.matches(
                for: query.text, translations: translator.translations, maximumCount: maximumCount
            )
            guard !Task.isCancelled, query == self.query else { return }
            suggestions = result
        }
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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.windowSize) private var windowSize
    @Environment(\.inSheet) private var inSheet
    @Binding var text: String
    @Binding var isPresented: Bool
    @FocusState private var isFocused: Bool
    let tagTranslator: TagTranslator
    let setting: Setting
    let prompt: Text?

    private var usesToolbar: Bool {
        DeviceUtil.isPad && !inSheet && sizeClass == .regular && windowSize.width >= 960
    }

    func body(content: Content) -> some View {
        content.searchable(
            text: Binding(
                get: { text },
                set: { text = TagSuggestionEngine.normalizedText($0) }
            ),
            isPresented: $isPresented,
            placement: usesToolbar ? .toolbar : .navigationBarDrawer(displayMode: .always),
            prompt: prompt ?? Text(L10n.Localizable.Beta.online)
        )
        .searchFocused($isFocused)
        .onChange(of: isFocused) { _, focused in
            if focused {
                text = TagSuggestionEngine.textForContinuedEditing(text)
            }
        }
        .overlay {
            TagSuggestionOverlay(
                keyword: $text,
                translator: tagTranslator,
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

                        if showsImages, let imageURL = suggestion.tag.valueImageURL {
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
        var result = ""
        var isQuoted = false
        var needsSeparator = false
        for input in text {
            let character: Character = input == "：" ? ":" : input
            if !isQuoted && character.isWhitespace {
                if result.last != " " { result.append(" ") }
                needsSeparator = false
                continue
            }
            if needsSeparator && character != "$" {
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
        let term = SearchTerm(token)
        return last == "$" || last == "\"" || (term.namespace != nil && !term.text.isEmpty) ? text + " " : text
    }

    @concurrent static func matches(
        for text: String, translations: [String: TagTranslation], maximumCount: Int?
    ) async -> [TagSuggestion] {
        let workers = min(3, translations.count / 4_096)
        guard workers > 1, let maximumCount, (1...16).contains(maximumCount) else {
            return suggestions(for: text, translations: translations, maximumCount: maximumCount)
        }
        guard !Task.isCancelled, var search = Search(text: text, maximumCount: maximumCount) else { return [] }

        // Slice the dictionary in iteration order without copying its entries.
        let values = translations.values
        let size = values.count / workers
        var slices = [Dictionary<String, TagTranslation>.Values.SubSequence]()
        var start = values.startIndex
        for index in 0..<workers {
            guard !Task.isCancelled else { return [] }
            let end = index == workers - 1 ? values.endIndex : values.index(start, offsetBy: size)
            slices.append(values[start..<end])
            start = end
        }

        while let keyword = search.nextKeyword() {
            let matches = await withTaskGroup(of: (Int, [TagSuggestion]).self) { group in
                for (index, slice) in slices.enumerated() {
                    group.addTask {
                        (index, rankedSuggestions(translations: slice, keyword: keyword, maximumCount: maximumCount))
                    }
                }
                var batches = Array(repeating: [TagSuggestion](), count: slices.count)
                for await (index, batch) in group { batches[index] = batch }
                // A global top-K entry must be in its slice's top K. Preserve the original order
                // for equal ranks, and apply the per-suffix limit before removing duplicates.
                return batches.joined().sorted(by: areInIncreasingRank).prefix(maximumCount)
            }
            search.append(matches)
        }
        return Task.isCancelled ? [] : search.result
    }

    static func suggestions(
        for text: String,
        translations: [String: TagTranslation],
        maximumCount: Int? = nil
    ) -> [TagSuggestion] {
        guard !translations.isEmpty, !Task.isCancelled,
              var search = Search(text: text, maximumCount: maximumCount) else { return [] }
        while let keyword = search.nextKeyword() {
            search.append(rankedSuggestions(
                translations: translations.values, keyword: keyword, maximumCount: maximumCount
            ))
        }
        return Task.isCancelled ? [] : search.result
    }

    private struct Search {
        private var keywords: ArraySlice<String>
        private let maximumCount: Int?
        private var existingWords = Set<String>()
        private(set) var result = [TagSuggestion]()

        init?(text: String, maximumCount: Int?) {
            guard maximumCount.map({ $0 > 0 }) ?? true else { return nil }
            let tokens = GalleryLocalSearchMatcher.tokens(in: normalizedText(text))
            let lastCompleted = tokens.lastIndex { ["\"", "$"].contains($0.last) }
            let start = lastCompleted.map { $0 + 1 } ?? 0
            guard start < tokens.count else { return nil }
            keywords = tokens[start...]
            self.maximumCount = maximumCount
        }

        mutating func nextKeyword() -> String? {
            guard !Task.isCancelled, !keywords.isEmpty, result.count != maximumCount else { return nil }
            defer { keywords.removeFirst() }
            return keywords.joined(separator: " ")
        }

        mutating func append(_ matches: some Sequence<TagSuggestion>) {
            for match in matches where existingWords.insert(match.tag.searchKeyword).inserted {
                result.append(match)
                if result.count == maximumCount { break }
            }
        }
    }

    static func completing(
        _ keyword: String,
        with suggestion: TagSuggestion
    ) -> String {
        let text = submittedText(keyword)
        guard text.hasSuffix(suggestion.originalKeyword) else { return keyword }
        let before = text.dropLast(suggestion.originalKeyword.count)
        guard before.last?.isWhitespace != false else { return keyword }
        let prefix = submittedText(String(before))
        let sign = suggestion.originalKeyword.hasPrefix("-") ? "-" : ""
        return (prefix.isEmpty ? "" : prefix + " ") + sign + suggestion.tag.searchKeyword + " "
    }

    private static func rankedSuggestions(
        translations: some Sequence<TagTranslation>,
        keyword: String,
        maximumCount: Int?
    ) -> [TagSuggestion] {
        let originalKeyword = keyword
        var keyword = keyword.hasPrefix("-") ? String(keyword.dropFirst()) : keyword
        guard !keyword.isEmpty else { return [] }
        var namespace: TagNamespace?
        if let colon = keyword.firstIndex(of: ":"),
           let kind = TagNamespace.resolve(String(keyword[..<colon])) {
            namespace = kind
            keyword = String(keyword[keyword.index(after: colon)...])
        }
        if keyword.first == "\"" { keyword.removeFirst() }
        guard namespace != nil || !keyword.isEmpty else { return [] }
        var suggestions = [TagSuggestion]()
        for translation in translations {
            if Task.isCancelled { return [] }
            guard namespace == nil || translation.namespace == namespace else { continue }
            let suggestion = keyword.isEmpty
                ? TagSuggestion(tag: translation, weight: 0, originalKeyword: originalKeyword)
                : translation.getSuggestion(keyword: keyword, originalKeyword: originalKeyword)
            guard keyword.isEmpty || suggestion.weight > 0 else { continue }
            if let maximumCount {
                if suggestions.count == maximumCount, let last = suggestions.last,
                   !areInIncreasingRank(suggestion, last) { continue }
                let index = suggestions.firstIndex { areInIncreasingRank(suggestion, $0) }
                suggestions.insert(suggestion, at: index ?? suggestions.count)
                if suggestions.count > maximumCount { suggestions.removeLast() }
            } else {
                suggestions.append(suggestion)
            }
        }
        if maximumCount == nil { suggestions.sort(by: areInIncreasingRank) }
        return suggestions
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

struct SearchTerm {
    let excluded: Bool
    let exact: Bool
    let prefix: String
    let namespace: TagNamespace?
    let text: String
    var isTag: Bool { namespace != nil || exact }

    init(_ token: String) {
        excluded = token.hasPrefix("-") && token.count > 1
        let body = excluded ? String(token.dropFirst()) : token
        let pair = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let key = pair.count == 2 ? pair[0].lowercased() : ""
        let kind = TagNamespace.resolve(key)
        namespace = kind
        prefix = kind == nil ? "" : key
        var name = (kind == nil ? body : String(pair[1])).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        exact = name.hasSuffix("$")
        if exact {
            name.removeLast()
            if name.last == "\"" { name.removeLast() }
        }
        text = name
    }

    func matches(_ gallery: Gallery, additional: [String]) -> Bool {
        if isTag {
            return gallery.tags.contains { tag in
                guard namespace == nil || namespace == tag.namespace else { return false }
                return tag.contents.contains { content in
                    exact ? content.text.caseInsensitiveCompare(text) == .orderedSame :
                        content.text.localizedCaseInsensitiveContains(text)
                }
            }
        }
        return gallery.title.localizedCaseInsensitiveContains(text) ||
            gallery.uploader?.localizedCaseInsensitiveContains(text) == true ||
            additional.contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

struct GalleryLocalSearchMatcher {
    let terms: [SearchTerm]
    private let deferredTagOrder: [SearchTerm]?

    init(_ query: String) {
        terms = Self.tokens(in: TagSuggestionEngine.submittedText(query))
            .map(SearchTerm.init).filter { !$0.text.isEmpty }
        // Terms are a conjunction. Reject by title/uploader before decoding
        // any database tag bytes, while preserving the public token order.
        if terms.count > 1, let lastText = terms.lastIndex(where: { !$0.isTag }),
           terms[..<lastText].contains(where: \.isTag) {
            deferredTagOrder = terms.filter { !$0.isTag } + terms.filter(\.isTag)
        } else {
            deferredTagOrder = nil
        }
    }

    func matches(_ gallery: Gallery, additional: [String] = []) -> Bool {
        if let deferredTagOrder, gallery.tagSnapshot.isDatabaseSnapshot {
            return deferredTagOrder.allSatisfy { $0.matches(gallery, additional: additional) != $0.excluded }
        }
        return terms.allSatisfy { $0.matches(gallery, additional: additional) != $0.excluded }
    }

    static func matches(gallery: Gallery, query: String, additionalText: [String] = []) -> Bool {
        Self(query).matches(gallery, additional: additionalText)
    }

    static func tokens(in query: String) -> [String] {
        var quoted = false
        return query.split { character in
            if character == "\"" { quoted.toggle() }
            return !quoted && character.isWhitespace
        }.map(String.init)
    }

}
