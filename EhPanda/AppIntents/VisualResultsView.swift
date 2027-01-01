//
//  VisualResultsView.swift
//  EhPanda
//

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension VisualSearchScope {
    private typealias Strings = L10n.Localizable.Visual

    var status: String {
        switch mode {
        case .online: Strings.onlineStatus(site.rawValue)
        case .disabled: Strings.offStatus
        case .privateBrowsing: Strings.privateStatus
        }
    }

    var disclosure: String {
        switch mode {
        case .online: Strings.onlineNotice(site.rawValue)
        case .disabled, .privateBrowsing: Strings.noUploadNotice(site.rawValue)
        }
    }

    var emptyHint: String {
        switch mode {
        case .online: Strings.noMatchHint
        case .disabled: Strings.offHint
        case .privateBrowsing: Strings.privateHint
        }
    }
}

// Only the local picker is optional. Visual Intelligence always needs the result destination.
#if IN_APP_IMAGE_SEARCH
struct VisualSearchButton: View {
    let show: (VisualSearchResults) -> Void
    @State private var scope: VisualSearchScope?
    @State private var choosingSource = false
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @State private var selection: PhotosPickerItem?
    @State private var work: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        Button {
            scope = AppIntentPreferences.visualSearchScope
            choosingSource = true
        } label: {
            if work == nil {
                Label(L10n.Localizable.Visual.results, systemImage: "photo.badge.magnifyingglass")
            } else {
                ProgressView()
            }
        }
        .disabled(work != nil)
        .confirmationDialog(
            scope?.status ?? L10n.Localizable.Visual.results, isPresented: $choosingSource,
            titleVisibility: .visible, presenting: scope
        ) { _ in
            Button(L10n.Localizable.Visual.files, systemImage: "folder") { choosingFile = true }
            Button(L10n.Localizable.Visual.photos, systemImage: "photo") { choosingPhoto = true }
            Button(role: .cancel) {}
        } message: { scope in
            Text(scope.disclosure)
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $selection, matching: .images,
                      preferredItemEncoding: .current)
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            start(.photo(item))
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): start(.file(url))
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { errorMessage = L10n.Localizable.Visual.invalid }
            }
        }
        .alert(errorMessage ?? "", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {}
        .onDisappear {
            work?.cancel()
            work = nil
        }
    }

    private func start(_ source: VisualSearchInput) {
        let epoch = BrowsingSession.recordingID
        guard let scope, scope == AppIntentPreferences.visualSearchScope else {
            errorMessage = L10n.Localizable.Visual.scopeChanged
            return
        }
        work?.cancel()
        work = Task {
            defer { if !Task.isCancelled { work = nil } }
            guard let input = try? await source.load(lookup: scope.uploadHost != nil) else {
                if !Task.isCancelled { errorMessage = L10n.Localizable.Visual.invalid }
                return
            }
            guard !Task.isCancelled, AppIntentPreferences.enablesVisualSearch else { return }
            guard epoch == BrowsingSession.recordingID, scope == AppIntentPreferences.visualSearchScope else {
                errorMessage = L10n.Localizable.Visual.scopeChanged
                return
            }
            let output = await GalleryVisualSearchService.shared.search(
                image: input.image, fileID: input.fileID, scope: scope
            )
            guard let output, scope.isCurrent else { return }
            show(output.results)
        }
    }
}

#endif

enum VisualSearchInput: Sendable {
    case file(URL)
    case photo(PhotosPickerItem)

    @concurrent func load(lookup: Bool) async throws -> (image: CGImage, fileID: VisualSearchNetwork.FileID?)? {
        let limit = 48 * 1024 * 1024
        let bytes: Data
        switch self {
        case .file(let url):
            guard url.isFileURL else { return nil }
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: limit + 1) else { return nil }
            bytes = data
        case .photo(let item):
            guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
            bytes = data
        }
        guard !Task.isCancelled, bytes.count <= limit,
              let image = VisualImage.thumbnail(bytes, maxSize: 1600) else { return nil }
        return (image, lookup ? .init(data: bytes) : nil)
    }
}

struct VisualResultsView: View {
    let results: VisualSearchResults
    let user: User
    @Binding var setting: Setting
    let blurRadius: Double
    let tagTranslator: TagTranslator
    let search: (String) -> Void

    @State private var loadedResults: VisualSearchResults?
    @State private var query = ""
    @State private var selection: String?
    @State private var galleries: [Gallery]?
    @State private var presentations = [String: GalleryListPresentation]()
    @State private var indexing = false

    var body: some View {
        Group {
            if let galleries {
                if galleries.isEmpty {
                    ContentUnavailableView(
                        results.onlineFailed ? L10n.Localizable.Visual.unavailable : L10n.Localizable.Visual.empty,
                        systemImage: results.onlineFailed ? "wifi.exclamationmark" : "photo.badge.magnifyingglass",
                        description: Text(
                            results.onlineFailed ? L10n.Localizable.Visual.retryHint : results.scope.emptyHint
                        )
                    )
                } else {
                    GenericList(
                        galleries: galleries, setting: setting, translationRevision: tagTranslator.renderRevision,
                        datasetIdentity: results.ids, presentations: presentations,
                        pageNumber: nil, loadingState: .idle, footerLoadingState: .idle,
                        navigateAction: { selection = $0 },
                        translateAction: { tagTranslator.lookup(word: $0, returnOriginal: !setting.translatesTags) }
                    )
                }
            } else {
                ProgressView()
            }
        }
        .safeAreaInset(edge: .top) {
            VStack {
                if results.onlineFailed, galleries?.isEmpty == false {
                    Label(L10n.Localizable.Visual.unavailable, systemImage: "wifi.exclamationmark")
                }
                if indexing {
                    Label(L10n.Localizable.Visual.indexing, systemImage: "clock")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .appNavigationTitle(L10n.Localizable.Visual.results)
        .navigationSubtitle(results.scope.status)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(L10n.Localizable.Visual.textSearch))
        .onSubmit(of: .search) { search(query) }
        .adaptiveGalleryDetail(selection: $selection, blurRadius: blurRadius) { gid in
            GalleryDetailContainer(
                gid: gid, user: user, setting: $setting, blurRadius: blurRadius, tagTranslator: tagTranslator
            )
        }
        .task(id: results) {
            guard !Task.isCancelled else { return }
            // A pop restarts this task. Refresh the records, but only seed
            // the editable OCR text and reset navigation for a new result set.
            if loadedResults != results {
                loadedResults = results
                query = results.query
                indexing = results.indexing
                selection = nil
                presentations = [:]
            }
            let records = results.ids.isEmpty ? [] : DatabaseClient.live.galleries(withIDs: results.ids)
            let byID = Dictionary(uniqueKeysWithValues: records.lazy.map { ($0.id, $0) })
            galleries = results.ids.compactMap { byID[$0] }
            var covers = [String: GalleryListPresentation]()
            if !byID.isEmpty {
                let library = await IntentGalleryService.shared.visualLibrary()
                guard !Task.isCancelled else { return }
                for item in library where byID[item.id] != nil {
                    covers[item.id] = .init(coverURL: item.gallery.coverURL, status: nil, localCover: item.coverFile)
                }
            }
            presentations = covers
            if indexing {
                await VisualCoverIndex.shared.finishPendingWork()
                if !Task.isCancelled { indexing = false }
            }
        }
    }
}
