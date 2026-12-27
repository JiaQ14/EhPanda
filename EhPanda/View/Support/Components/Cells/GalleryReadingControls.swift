//
//  GalleryReadingControls.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

enum GalleryStyle {
    static let coverRadius: CGFloat = 8
    static let contentRadius: CGFloat = 12
    static let gutter: CGFloat = 16
    static let spacing: CGFloat = 12
}

extension ReadingStatus {
    var title: String {
        switch self {
        case .unread: L10n.Localizable.Books.unread
        case .reading: L10n.Localizable.Books.reading
        case .finished: L10n.Localizable.Books.finished
        }
    }
}

struct GalleryReadingActions: View {
    let gallery: Gallery

    var body: some View {
        let library = ReadingLibrary.shared
        let record = library.record(gallery.id)
        let status = record.status(total: gallery.pageCount)
        if gallery.pageCount > 0 && library.ready {
            if status != .finished {
                Button {
                    library.mark([gallery], finished: true)
                } label: {
                    Label(L10n.Localizable.Books.markRead, systemImage: "checkmark.circle")
                }
            }
            if status != .unread {
                Button {
                    library.mark([gallery], finished: false)
                } label: {
                    Label(L10n.Localizable.Books.markUnread, systemImage: "circle")
                }
            }
            if status == .reading, !record.metadata.hidden {
                Button {
                    library.hide(gallery.id)
                } label: {
                    Label(L10n.Localizable.Books.hide, systemImage: "eye.slash")
                }
            }
        }
    }
}

struct GalleryRatingLabel: View {
    let rating: Float

    var body: some View {
        if rating > 0 {
            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .imageScale(.small)
                    .foregroundStyle(.orange)
                Text(rating, format: .number.precision(.fractionLength(1)))
                    .fontWeight(.medium)
                    .monospacedDigit()
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.Localizable.GalleryInfosView.Title.averageRating)
            .accessibilityValue(rating.formatted(.number.precision(.fractionLength(1))))
        }
    }
}

struct GalleryMetadata: View {
    let gallery: Gallery

    var body: some View {
        HStack(spacing: 8) {
            GalleryRatingLabel(rating: gallery.rating)
            if let language = gallery.language {
                ViewThatFits(in: .horizontal) {
                    Text(language.value).fixedSize()
                    Text(language.abbreviation)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                Image(systemSymbol: .photoOnRectangleAngled)
                Text(gallery.pageCount.formatted())
            }
            .layoutPriority(1)
        }
        .lineLimit(1)
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

struct GalleryProgressOverlay: View {
    let gallery: Gallery
    var showPageCount = false

    var body: some View {
        ProgressBadgeContent(
            id: gallery.id,
            downloaded: ReadingLibrary.shared.downloaded.contains(gallery.id),
            showPageCount: showPageCount,
            pageCount: gallery.pageCount
        )
    }
}

// The completed ID set is shared by all covers. Keep its observation above
// this boundary so unrelated downloads don't re-read each book's progress.
private struct ProgressBadgeContent: View {
    let id: String
    let downloaded: Bool
    let showPageCount: Bool
    let pageCount: Int

    var body: some View {
        let record = ReadingLibrary.shared.record(id)
        let status = record.status(total: pageCount)
        VStack(alignment: .leading, spacing: 6) {
            if downloaded || status != .unread || showPageCount {
                HStack(spacing: 4) {
                    if downloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .accessibilityLabel(L10n.Localizable.DetailView.Cache.Status.cached)
                    }
                    if status == .finished {
                        Image(systemName: "checkmark")
                            .accessibilityLabel(status.title)
                    } else if status == .reading {
                        Text(record.fraction(total: pageCount).formatted(.percent.precision(.fractionLength(0))))
                    } else if showPageCount {
                        ViewThatFits(in: .horizontal) {
                            Text(L10n.Localizable.Common.Value.pages("\(pageCount)")).fixedSize()
                            Text(pageCount.formatted())
                        }
                    }
                }
                .lineLimit(1)
                .font(.caption2.bold().monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.black.opacity(0.72), in: Capsule())
                .padding(6)
                .accessibilityElement(children: .combine)
            }
            if status == .reading {
                GeometryReader { proxy in
                    Rectangle().fill(Color.accentColor)
                        .frame(width: proxy.size.width * record.fraction(total: pageCount))
                }
                .frame(height: 3)
                .background(.black.opacity(0.4))
            }
        }
        .allowsHitTesting(false)
    }
}

// The reader opened directly from a shelf owns its store and cancellation scope.
struct ShelfReader: View {
    @State private var store: StoreOf<ReadingReducer>

    init(gallery: Gallery, setting: Binding<Setting>, blurRadius: Double, page: Int? = nil) {
        self.gallery = gallery
        self.initialPage = page
        _setting = setting
        self.blurRadius = blurRadius
        var initial = ReadingReducer.State()
        initial.requestedPage = page
        _store = State(initialValue: Store(initialState: initial) { ReadingReducer() })
    }

    @Environment(\.dismiss) private var dismiss
    let gallery: Gallery
    private let initialPage: Int?
    @Binding var setting: Setting
    let blurRadius: Double

    var body: some View {
        ReadingView(store: store, gid: gallery.id, setting: $setting, blurRadius: blurRadius, initialPage: initialPage) {
            dismiss()
        }
        .autoBlur(radius: blurRadius)
        .onDisappear { store.send(.teardown) }
    }
}
