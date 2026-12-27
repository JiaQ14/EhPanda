//
//  GalleryThumbnailCell.swift
//  EhPanda
//

import SwiftUI
import Kingfisher

struct GalleryThumbnailCell: View {
    static let statusInformationHeight: CGFloat = 68

    // Only the unconstrained text width is reusable. Image presence, row
    // wrapping and the available column width still belong to this layout.
    struct TagWidths {
        private var font: UIFont?
        private var widths = [Data: CGFloat]()

        mutating func width(of text: String, font: UIFont) -> CGFloat {
            guard text.utf8.count <= 128 else {
                return (text as NSString).size(withAttributes: [.font: font]).width
            }
            if self.font != font {
                self.font = font
                widths.removeAll(keepingCapacity: true)
            }
            let key = Data(text.utf8)
            if let hit = widths[key] { return hit }
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            if widths.count == 512 { widths.removeAll(keepingCapacity: true) }
            widths[key] = width
            return width
        }
    }

    @MainActor private static var tagWidths = TagWidths()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private let gallery: Gallery
    private let setting: Setting
    private let availableWidth: CGFloat
    private let informationHeight: CGFloat
    private let presentation: GalleryListPresentation?
    private let actions: [GalleryListAction]
    private let translateAction: ((String) -> (String, TagTranslation?))?

    init(
        gallery: Gallery,
        setting: Setting,
        availableWidth: CGFloat = Defaults.ImageSize.rowW * 2,
        presentation: GalleryListPresentation? = nil,
        actions: [GalleryListAction] = [],
        translateAction: ((String) -> (String, TagTranslation?))? = nil
    ) {
        self.gallery = gallery
        self.setting = setting
        self.availableWidth = availableWidth
        self.presentation = presentation
        self.actions = actions
        self.informationHeight = Self.informationHeight(
            gallery: gallery,
            setting: setting,
            availableWidth: availableWidth,
            presentation: presentation,
            translateAction: translateAction
        )
        self.translateAction = translateAction
    }

    private var tagColor: Color {
        colorScheme == .light ? Color(.systemGray5) : Color(.systemGray4)
    }
    private var coverPixelSize: CGSize {
        let width = max(availableWidth, 1)
        return .init(
            width: width * displayScale,
            height: width / Defaults.ImageSize.rowAspect * displayScale
        )
    }

    static func informationHeight(
        gallery: Gallery,
        setting: Setting,
        availableWidth: CGFloat,
        presentation: GalleryListPresentation? = nil,
        translateAction: ((String) -> (String, TagTranslation?))? = nil
    ) -> CGFloat {
        if setting.listDisplayMode == .covers { return 0 }
        let contentWidth = max(availableWidth - 4, 1)
        let font = UIFont.preferredFont(forTextStyle: .callout)
        let weight = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        let bounds = (gallery.title as NSString).boundingRect(
            with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: weight], context: nil
        )
        let titleLines = min(3, max(1, ceil(bounds.height / weight.lineHeight)))
        var height = 22 + titleLines * ceil(weight.lineHeight)
            + ceil(UIFont.preferredFont(forTextStyle: .footnote).lineHeight)
            + ceil(UIFont.preferredFont(forTextStyle: .caption1).lineHeight)

        if setting.showsTagsInList, !gallery.tags.isEmpty {
            let tagContents = gallery.tagContents(maximum: setting.listTagsNumberMaximum)
            let tagFont = UIFont.boldSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize)
            var rowCount = 1
            var rowWidth = CGFloat.zero
            for content in tagContents {
                let translation = translateAction?(content.rawNamespace + content.text).1
                let value = translation?.displayValue ?? content.text
                let text = setting.showsImagesInTags ? value : value.emojisRipped
                let imageWidth: CGFloat =
                    setting.showsImagesInTags && translation?.valueImageURL != nil ? tagFont.lineHeight + 2 : 0
                let tagWidth = min(
                    contentWidth,
                    ceil(tagWidths.width(of: text, font: tagFont)) + imageWidth + 8
                )
                if rowWidth > 0, rowWidth + 4 + tagWidth > contentWidth {
                    rowCount += 1
                    rowWidth = tagWidth
                } else {
                    rowWidth += (rowWidth > 0 ? 4 : 0) + tagWidth
                }
                if rowCount == 4 { break }
            }

            if !tagContents.isEmpty {
                height += 5 + CGFloat(rowCount) * (ceil(tagFont.lineHeight) + 4) + CGFloat(rowCount - 1) * 4
            }
        }

        if presentation?.status != nil {
            height += statusInformationHeight
        }

        return ceil(height)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GalleryStyle.coverRadius, style: .continuous)
        let coversOnly = setting.listDisplayMode == .covers
        let coverURL = presentation?.coverURL ?? gallery.coverURL

        VStack(alignment: .leading, spacing: 0) {
            KFImage(coverURL)
                .placeholder { Placeholder(style: .activity(ratio: Defaults.ImageSize.rowAspect)) }
                .downsampling(size: coverPixelSize)
                .backgroundDecode()
                .loadDiskFileSynchronously(false)
                .cancelOnDisappear(true)
                .cacheMemoryOnly(coverURL?.isFileURL == true)
                .fade(duration: 0.15)
                .resizable()
                .scaledToFill()
                .frame(
                    width: availableWidth,
                    height: availableWidth / Defaults.ImageSize.rowAspect
                )
                .overlay(alignment: .bottomLeading) {
                    GalleryProgressOverlay(gallery: gallery, showPageCount: coversOnly)
                }
                .clipShape(shape)
                .accessibilityLabel(gallery.title)
            if !coversOnly {
                information
            }
        }
        .contentShape(.rect)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(gallery.title).font(.callout.weight(.semibold)).lineLimit(3)
            let tagContents = setting.showsTagsInList ? gallery.tagContents(maximum: setting.listTagsNumberMaximum) : []
            if !tagContents.isEmpty {
                TagCloudView(data: tagContents) { content in
                    let translation = translateAction?(content.rawNamespace + content.text).1
                    TagCloudCell(
                        text: translation?.displayValue ?? content.text,
                        imageURL: setting.showsImagesInTags ? translation?.valueImageURL : nil,
                        showsImages: setting.showsImagesInTags,
                        font: .caption2, padding: .init(top: 2, leading: 4, bottom: 2, trailing: 4),
                        textColor: content.backgroundColor != nil ? content.textColor ?? .secondary : .secondary,
                        backgroundColor: content.backgroundColor ?? tagColor
                    )
                }
                .clipped()
                .layoutPriority(-1)
            }
            CategoryLabel(gallery: gallery).font(.caption)
            GalleryMetadata(gallery: gallery)
            if let status = presentation?.status {
                Divider()
                GalleryListStatusView(
                    status: status,
                    actions: actions,
                    compact: true
                )
                .frame(
                    height: Self.statusInformationHeight - 10,
                    alignment: .top
                )
                .clipped()
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 2)
        .frame(height: informationHeight, alignment: .top)
        .clipped()
    }
}

struct GalleryThumbnailCell_Previews: PreviewProvider {
    static var previews: some View {
        GalleryThumbnailCell(gallery: .preview, setting: Setting())
            .preferredColorScheme(.dark)
    }
}
