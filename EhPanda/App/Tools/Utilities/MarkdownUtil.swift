//
//  MarkdownUtil.swift
//  EhPanda
//

import CommonMark
import Foundation

struct MarkdownUtil {
    struct Label {
        let text: String?
        let imageURL: URL?
    }

    // A tag uses only the first text node and first valid image, not all
    // descendants of links, emphasis, headings or code blocks.
    static func label(markdown: String) -> Label {
        var text: String?
        var imageURL: URL?
        if let document = try? Document(markdown: markdown) {
            for case let .paragraph(paragraph) in document.blocks {
                for inline in paragraph.text {
                    switch inline {
                    case .text(let value) where text == nil:
                        text = value
                    case .image(let image) where imageURL == nil:
                        imageURL = validURL(for: image)
                    default: continue
                    }
                    if text != nil && imageURL != nil { return Label(text: text, imageURL: imageURL) }
                }
            }
        }
        return Label(text: text, imageURL: imageURL)
    }

    static func parseTexts(markdown: String) -> [String] {
        paragraphValues(markdown) { inline in
            guard case .text(let text) = inline else { return nil }
            return text
        }
    }

    static func parseLinks(markdown: String) -> [URL] {
        paragraphValues(markdown) { inline in
            guard case .link(let link) = inline else { return nil }
            return link.url
        }
    }

    static func parseImages(markdown: String) -> [URL] {
        paragraphValues(markdown) { inline in
            guard case .image(let image) = inline else { return nil }
            return validURL(for: image)
        }
    }

    private static func validURL(for image: CommonMark.Image) -> URL? {
        if image.url?.absoluteString.isValidURL == true { return image.url }
        if let title = image.title, title.isValidURL { return URL(string: title) }
        return nil
    }

    private static func paragraphValues<Value>(_ markdown: String, extract: (Inline) -> Value?) -> [Value] {
        guard let document = try? Document(markdown: markdown) else { return [] }
        var results = [Value]()
        for case let .paragraph(paragraph) in document.blocks {
            for inline in paragraph.text {
                if let value = extract(inline) { results.append(value) }
            }
        }
        return results
    }
}
