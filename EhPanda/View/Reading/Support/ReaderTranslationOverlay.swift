//
//  ReaderTranslationOverlay.swift
//  EhPanda
//

import UIKit
import CoreImage

struct ReaderPaper: Codable, Equatable, Sendable {
    var red: Int
    var green: Int
    var blue: Int

    static let white = Self(red: 255, green: 255, blue: 255)
    var isDark: Bool { 299 * red + 587 * green + 114 * blue < 132_000 }
    var color: UIColor {
        UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    func matches(_ other: Self) -> Bool {
        max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue)) < 36
    }
}

// All sampling is done once on a reduced, upright copy, never on the scrolled view.
struct ReaderImageSample {
    private static let size = 384
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let values: [UInt8]

    init?(image: CGImage, orientation: CGImagePropertyOrientation) {
        let size = Self.size
        let input = CIImage(cgImage: image).oriented(orientation)
        let scale = CGAffineTransform(scaleX: CGFloat(size) / input.extent.width,
                                      y: CGFloat(size) / input.extent.height)
        guard let image = Self.context.createCGImage(input.transformed(by: scale),
                                                     from: CGRect(x: 0, y: 0, width: size, height: size)),
              let buffer = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                     bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = buffer.data else { return nil }
        buffer.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        values = Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: size * size * 4))
    }

    private func pixel(_ x: CGFloat, _ y: CGFloat) -> ReaderPaper {
        let size = Self.size
        func index(_ value: CGFloat) -> Int { min(max(Int(value * CGFloat(size)), 0), size - 1) }
        let offset = (index(y) * size + index(x)) * 4
        return ReaderPaper(red: Int(values[offset]), green: Int(values[offset + 1]), blue: Int(values[offset + 2]))
    }

    func paper(at rect: CGRect) -> ReaderPaper {
        // Favor the edges: in a small, densely inked character the center isn't paper.
        let pad = min(rect.width, rect.height) * 0.08
        let area = rect.insetBy(dx: -pad, dy: -pad)
        var colors = [ReaderPaper]()
        for row in 0...8 {
            for column in 0...8 where row % 4 == 0 || column % 4 == 0 {
                colors.append(pixel(area.minX + area.width * CGFloat(column) / 8,
                                    area.minY + area.height * CGFloat(row) / 8))
            }
        }
        // Prefer the dominant local shade over a synthetic gray between ink and paper.
        let clusters = Dictionary(grouping: colors) { ($0.red / 32) * 64 + ($0.green / 32) * 8 + $0.blue / 32 }
        if let dominant = clusters.values.max(by: { $0.count < $1.count }), dominant.count * 3 >= colors.count {
            colors = dominant
        }
        let middle = colors.count / 2
        return ReaderPaper(red: colors.map(\.red).sorted()[middle],
                           green: colors.map(\.green).sorted()[middle],
                           blue: colors.map(\.blue).sorted()[middle])
    }

    // A dark border in the gap is stronger evidence than line spacing alone.
    func separates(_ first: ReaderTextBlock, _ second: ReaderTextBlock) -> Bool {
        let prev = first.rect, next = second.rect
        let vertical = first.vertical
        let gap = vertical
            ? CGRect(x: next.maxX, y: max(prev.minY, next.minY), width: prev.minX - next.maxX,
                     height: min(prev.maxY, next.maxY) - max(prev.minY, next.minY))
            : CGRect(x: max(prev.minX, next.minX), y: prev.maxY,
                     width: min(prev.maxX, next.maxX) - max(prev.minX, next.minX), height: next.minY - prev.maxY)
        let color = paper(at: prev)
        guard color.matches(paper(at: next)) else { return true }
        let count = Int((vertical ? gap.width : gap.height) * CGFloat(Self.size))
        guard count > 1 else { return false }
        for step in 1...count {
            let position = CGFloat(step) / CGFloat(count + 1)
            var different = 0
            for index in 1...9 {
                let fraction = CGFloat(index) / 10
                let sample = pixel(gap.minX + gap.width * (vertical ? position : fraction),
                                   gap.minY + gap.height * (vertical ? fraction : position))
                if !color.matches(sample) { different += 1 }
            }
            if different >= 6 { return true }
        }
        return false
    }

    func availableRect(around rect: CGRect, paper: ReaderPaper) -> CGRect {
        let stride = 1 / CGFloat(Self.size)
        let limit = CGRect(x: 0, y: 0, width: 1, height: 1)
        var area = rect
        // Grow by one sample at a time. Check the whole new edge, including corners.
        for (horizontal, sign) in [(true, -1), (true, 1), (false, -1), (false, 1)] {
            let maximum = min(horizontal ? 0.065 : 0.042, (horizontal ? rect.width : rect.height) * 1.5)
            for _ in 0..<Int(maximum / stride) {
                let edge = horizontal ? (sign < 0 ? area.minX : area.maxX) : (sign < 0 ? area.minY : area.maxY)
                let position = edge + CGFloat(sign) * stride
                guard (0...1).contains(position) else { break }
                var different = 0
                for index in 0...12 {
                    let fraction = CGFloat(index) / 12
                    let sample = horizontal
                        ? pixel(position, area.minY + fraction * area.height)
                        : pixel(area.minX + fraction * area.width, position)
                    if !paper.matches(sample) { different += 1 }
                }
                guard different <= 1 else { break }
                if horizontal {
                    area.size.width += stride
                    if sign < 0 { area.origin.x -= stride }
                } else {
                    area.size.height += stride
                    if sign < 0 { area.origin.y -= stride }
                }
            }
        }
        return area.intersection(limit)
    }
}

private final class ReaderCaptionLabel: UILabel {
    private(set) var overflow = false
    private(set) var columns = [String]()

    func fit(_ block: ReaderTextBlock, in candidates: [CGRect], maximum: Int) {
        let text = block.text
        self.text = text
        accessibilityLabel = text
        columns = []
        overflow = false
        lineBreakMode = .byWordWrapping
        let vertical = block.vertical
            && text.range(of: "[ぁ-ヿ㐀-鿿]", options: .regularExpression) != nil
            && text.range(of: "[a-zA-Z]{3}", options: .regularExpression) == nil
        // Prefer a small mask at a comfortable size to a large patch over the artwork.
        for size in stride(from: maximum, through: 9, by: -1) {
            font = .systemFont(ofSize: CGFloat(size), weight: .medium)
            for candidate in candidates {
                let box = candidate.insetBy(dx: 2, dy: 1)
                guard candidate.width >= CGFloat(size + 4), candidate.height >= font.lineHeight + 2 else { continue }
                if vertical, box.height > box.width * 1.1 {
                    guard !text.isEmpty else { continue }
                    let rows = Int(box.height / font.lineHeight)
                    let count = (text.count + rows - 1) / rows
                    guard CGFloat(count) * font.lineHeight <= box.width else { continue }
                    let perColumn = (text.count + count - 1) / count
                    let characters = Array(text)
                    columns = stride(from: 0, to: characters.count, by: perColumn).map {
                        String(characters[$0..<min($0 + perColumn, characters.count)])
                    }
                } else {
                    let fit = sizeThatFits(CGSize(width: box.width, height: .greatestFiniteMagnitude))
                    guard fit.height <= box.height, fit.width <= box.width + 0.5 else { continue }
                }
                frame = candidate
                setNeedsDisplay()
                return
            }
        }
        overflow = true
        lineBreakMode = .byTruncatingTail
        frame = candidates.last ?? .zero
        if frame.height < font.lineHeight + 2 || frame.width < 14 {
            self.text = "…"
            font = .boldSystemFont(ofSize: max(5, min(frame.width, frame.height) * 0.75))
        }
        setNeedsDisplay()
    }

    override func drawText(in rect: CGRect) {
        guard !columns.isEmpty else {
            super.drawText(in: bounds.insetBy(dx: 2, dy: 1))
            return
        }
        let step = font.lineHeight
        let right = bounds.midX + CGFloat(columns.count - 1) * step / 2
        let top = bounds.midY - CGFloat(columns[0].count) * step / 2
        let attributes: [NSAttributedString.Key: Any] = [.font: font as Any, .foregroundColor: textColor as Any]
        for (column, string) in columns.enumerated() {
            for (row, character) in string.enumerated() {
                let glyph = String(character)
                let width = glyph.size(withAttributes: attributes).width
                glyph.draw(at: CGPoint(x: right - CGFloat(column) * step - width / 2,
                                       y: top + CGFloat(row) * step), withAttributes: attributes)
            }
        }
    }
}

@MainActor
final class ReaderTranslationOverlay: UIView {
    private typealias Strings = L10n.Localizable.ReadingView.TextMode
    private var requestID = UUID()
    private var page: ReaderTranslationPage?
    private weak var translator: ReaderTranslator?
    private var imageSize = CGSize.zero
    private var blocks = [ReaderTextBlock]()
    private var labels = [ReaderCaptionLabel]()
    private var expanded: UILabel?
    private var status: UILabel?
    private var canRetry = false
    private var hideTask: Task<Void, Never>?
    private var lastSize = CGSize.zero

    func show(page: ReaderTranslationPage, image: UIImage, translator: ReaderTranslator) {
        cancel()
        self.page = page
        self.translator = translator
        imageSize = image.size
        isUserInteractionEnabled = false
        clipsToBounds = true
        showStatus(Strings.busy)
        translator.request(page, image: image, id: requestID) { [weak self, requestID] result in
            guard let self, self.requestID == requestID else { return }
            switch result {
            case .translated(let blocks):
                status?.removeFromSuperview()
                status = nil
                self.blocks = blocks
                labels = blocks.map { block in
                    let label = ReaderCaptionLabel()
                    label.text = block.text
                    label.textAlignment = .center
                    label.numberOfLines = 0
                    label.clipsToBounds = true
                    label.backgroundColor = block.paper.color
                    label.textColor = block.paper.isDark ? .white : .black
                    label.layer.cornerRadius = 2
                    self.addSubview(label)
                    return label
                }
                setNeedsLayout()
            case .noText: showStatus(Strings.noText, temporary: true)
            case .sameLanguage: showStatus(Strings.sameLanguage, temporary: true)
            case .unavailable: showStatus(Strings.unsupported, temporary: true)
            case .failed:
                canRetry = true
                showStatus(Strings.failed)
            }
        }
    }

    func cancel() {
        if let page { translator?.remove(requestID, for: page) }
        page = nil
        requestID = UUID()
        hideTask?.cancel()
        expanded?.removeFromSuperview()
        expanded = nil
        status?.removeFromSuperview()
        status = nil
        labels.forEach { $0.removeFromSuperview() }
        labels = []
        blocks = []
        canRetry = false
        lastSize = .zero
    }

    private func makeLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textAlignment = .center
        label.numberOfLines = 0
        label.lineBreakMode = .byCharWrapping
        label.clipsToBounds = true
        addSubview(label)
        return label
    }

    private func showStatus(_ text: String, temporary: Bool = false) {
        let label = status ?? makeLabel(text)
        status = label
        label.text = text
        label.backgroundColor = UIColor.black.withAlphaComponent(0.76)
        label.textColor = .white
        label.layer.cornerRadius = 12
        label.font = .preferredFont(forTextStyle: .footnote)
        setNeedsLayout()
        if temporary {
            hideTask = Task { [weak label] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { label?.isHidden = true }
            }
        }
    }

    func translation(at point: CGPoint) -> String? {
        if let expanded, expanded.frame.contains(point) { return expanded.text }
        return labels.last { !$0.isHidden && $0.frame.contains(point) }?.accessibilityLabel
    }

    func handleTap(_ point: CGPoint, image: UIImage) -> Bool {
        if let expanded {
            expanded.removeFromSuperview()
            self.expanded = nil
            labels.forEach { $0.isHidden = false }
            hideTask?.cancel()
            return true
        }
        if canRetry, let status, status.frame.insetBy(dx: -8, dy: -8).contains(point),
           let page, let translator {
            translator.retry()
            show(page: page, image: image, translator: translator)
            return true
        }
        guard let label = labels.last(where: { $0.frame.contains(point) }) else { return false }
        hideTask?.cancel()
        let wasHidden = label.isHidden
        labels.forEach { $0.isHidden = false }
        if !wasHidden {
            label.isHidden = true
            if label.overflow, let text = label.accessibilityLabel {
                let full = makeLabel(text)
                full.backgroundColor = UIColor.black.withAlphaComponent(0.92)
                full.textColor = .white
                full.font = .preferredFont(forTextStyle: .body)
                full.layer.cornerRadius = 8
                let width = max(1, min(bounds.width - 16, 380))
                let fit = full.sizeThatFits(CGSize(width: max(1, width - 24), height: .greatestFiniteMagnitude))
                let height = min(ceil(fit.height) + 20, bounds.height)
                full.adjustsFontSizeToFitWidth = true
                full.minimumScaleFactor = 0.55
                let origin = label.frame.maxY + 8 + height <= bounds.height
                    ? label.frame.maxY + 8 : max(0, label.frame.minY - height - 8)
                full.frame = CGRect(x: bounds.midX - width / 2, y: origin, width: width, height: height)
                expanded = full
            }
            let seconds = label.overflow ? 6 : 2
            hideTask = Task { [weak self, weak label] in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled {
                    label?.isHidden = false
                    self?.expanded?.removeFromSuperview()
                    self?.expanded = nil
                }
            }
        }
        return true
    }

    static func imageRect(for image: CGSize, in bounds: CGRect) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = min(bounds.width / image.width, bounds.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = Self.imageRect(for: imageSize, in: bounds)
        guard !area.isEmpty else { return }
        if let status {
            let fit = status.sizeThatFits(CGSize(width: max(area.width - 40, 1), height: .greatestFiniteMagnitude))
            let width = min(area.width, ceil(fit.width) + 24)
            let height = min(area.height, ceil(fit.height) + 12)
            status.frame = CGRect(x: area.midX - width / 2,
                                  y: max(area.minY, area.maxY - min(105, area.height * 0.22) - height),
                                  width: width, height: height)
        }
        guard !labels.isEmpty, lastSize != bounds.size else { return }
        lastSize = bounds.size
        expanded?.removeFromSuperview()
        expanded = nil
        func project(_ rect: CGRect) -> CGRect {
            CGRect(x: area.minX + rect.minX * area.width, y: area.minY + rect.minY * area.height,
                   width: area.width * rect.width, height: area.height * rect.height).intersection(area)
        }
        var frames = blocks.map { project($0.rect) }
        for (index, label) in labels.enumerated() {
            let original = frames[index]
            let block = blocks[index]
            let available = block.availableRect.map(project) ?? original.insetBy(dx: -5, dy: -4).intersection(area)
            var maximum = available.union(original)
            // Clip expansion toward neighbors, retaining free space on the other three sides.
            for other in frames.indices where other != index && maximum.intersects(frames[other]) {
                let neighbor = frames[other]
                if neighbor.minX >= original.maxX {
                    maximum.size.width = neighbor.minX - maximum.minX
                } else if neighbor.maxX <= original.minX {
                    maximum.size.width = maximum.maxX - neighbor.maxX
                    maximum.origin.x = neighbor.maxX
                } else if neighbor.minY >= original.maxY {
                    maximum.size.height = neighbor.minY - maximum.minY
                } else if neighbor.maxY <= original.minY {
                    maximum.size.height = maximum.maxY - neighbor.maxY
                    maximum.origin.y = neighbor.maxY
                } else {
                    maximum = original
                }
            }
            let padding = min(4, max(1, area.width / 160))
            var candidates = [1.0, 2.5, 5.0].map { factor in
                original.insetBy(dx: -padding * factor, dy: -padding * factor).intersection(maximum)
            }
            candidates.append(maximum)
            let dimension = block.vertical ? original.width : original.height
            let preferred = max(12, min(Int(dimension * 0.85), Int(area.width / 23), 25))
            label.fit(block, in: candidates, maximum: preferred)
            frames[index] = label.frame
        }
    }
}
