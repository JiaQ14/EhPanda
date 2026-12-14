//
//  ReaderPages.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct ReaderPages: View {
    let store: StoreOf<ReadingReducer>
    let current: Int
    let close: () -> Void
    let jump: (Int) -> Void

    @State private var bookmarksOnly = false
    @State private var input = ""
    @FocusState private var editing: Bool
    private let library = ReadingLibrary.shared
    private typealias Strings = L10n.Localizable.Books

    private var gallery: Gallery { store.gallery }
    private var total: Int { gallery.pageCount }
    private var bookmarks: Set<Int> { library.record(gallery.id).metadata.bookmarks }

    static func destination(_ text: String, total: Int) -> Int? {
        guard let page = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              page > 0, page <= total else { return nil }
        return page
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker(Strings.overview, selection: $bookmarksOnly) {
                    Text(Strings.all).tag(false)
                    Text(Strings.bookmarks).tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                HStack {
                    TextField(Strings.jump, text: $input)
                        .keyboardType(.numberPad)
                        .focused($editing)
                        .onSubmit(go)
                        .textFieldStyle(.roundedBorder)
                    Text("/ \(total)").foregroundStyle(.secondary).monospacedDigit()
                    Button(Strings.jump, systemImage: "arrow.right.circle.fill", action: go)
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .disabled(Self.destination(input, total: total) == nil)
                }
                .padding(.horizontal)
                if library.saveFailed {
                    Text(Strings.saveError).font(.footnote).foregroundStyle(.red)
                }
                pages
            }
            .navigationTitle(Strings.overview)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close, action: close)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("reader.pages.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    bookmarkButton(current)
                }
            }
        }
    }

    private var pages: some View {
        let indices = bookmarksOnly
            ? bookmarks.filter { $0 > 0 && $0 <= total }.sorted()
            : Array(1..<(max(total, 0) + 1))
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 150), spacing: 12)], spacing: 16) {
                    ForEach(indices, id: \.self) { index in
                        let local = store.imageURLs[index].flatMap { $0.isFileURL ? $0 : nil }
                        PreviewGridCell(
                            index: index, originalURL: local ?? store.previewURLs[index],
                            revision: local == nil ? nil : store.cachePageIdentifiers[index],
                            selectAction: { select(index) },
                            loadAction: { store.send(.fetchPreviewURLs(index)) }
                        )
                        .equatable()
                        .padding(4)
                        .background {
                            if current == index {
                                RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 2)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if bookmarks.contains(index) {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .background(.black.opacity(0.7), in: Circle())
                                    .allowsHitTesting(false)
                            }
                        }
                        .contextMenu { bookmarkButton(index) }
                        .id(index)
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                if indices.isEmpty { ContentUnavailableView(Strings.bookmarks, systemImage: "bookmark") }
            }
            .onChange(of: bookmarksOnly, initial: true) {
                if let page = indices.contains(current) ? current : indices.first {
                    proxy.scrollTo(page, anchor: .center)
                }
            }
        }
    }

    private func bookmarkButton(_ page: Int) -> some View {
        let saved = bookmarks.contains(page)
        return Button {
            library.toggleBookmark(gallery.id, page: page, total: total)
        } label: {
            Label(saved ? Strings.removeBookmark : Strings.addBookmark,
                  systemImage: saved ? "bookmark.fill" : "bookmark")
        }
    }

    private func go() {
        if let index = Self.destination(input, total: total) { select(index) }
    }

    private func select(_ page: Int) {
        editing = false
        jump(page)
        close()
    }
}
