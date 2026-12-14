//
//  CacheSettingView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct CacheSettingView: View {
    @Bindable var store: StoreOf<GeneralSettingReducer>
    @State private var bytes: Int64 = 0
    @State private var textBytes = 0
    @State private var clearText = false
    @State private var cacheError = false
    @AppStorage("library.directReading") private var direct = false
    @Binding var imageQuality: CacheImageQuality
    @Binding var concurrentDownloads: Int
    @Binding var allowsCellularAccess: Bool
    @Binding var resumesAutomatically: Bool
    let isRefreshingLibrary: Bool
    let refreshFailed: Bool
    let refreshLibraryAction: () -> Void

    var body: some View {
        Form {
            Section {
                Toggle(L10n.Localizable.Books.direct, isOn: $direct)
            }
            Section {
                Picker(
                    L10n.Localizable.CacheSettingView.Title.imageQuality,
                    selection: $imageQuality
                ) {
                    ForEach(CacheImageQuality.allCases) {
                        Text($0.value).tag($0)
                    }
                }
                .pickerStyle(.menu)

                Stepper(value: $concurrentDownloads, in: 1...6) {
                    LabeledContent(
                        L10n.Localizable.CacheSettingView.Title.concurrentDownloads,
                        value: "\(concurrentDownloads)"
                    )
                }

                Toggle(
                    L10n.Localizable.CacheSettingView.Title.allowsCellularAccess,
                    isOn: $allowsCellularAccess
                )

                Toggle(
                    L10n.Localizable.CacheSettingView.Title.resumesAutomatically,
                    isOn: $resumesAutomatically
                )
            } header: {
                Text(L10n.Localizable.CacheSettingView.Section.Title.download)
            } footer: {
                Text(L10n.Localizable.CacheSettingView.Section.Footer.download)
            }

            Section {
                LabeledContent(
                    L10n.Localizable.CacheSettingView.Title.location,
                    value: "Downloads"
                )
                LabeledContent(L10n.Localizable.GalleryInfosView.Title.fileSize,
                               value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                Button(action: refreshLibraryAction) {
                    HStack {
                        Label(
                            L10n.Localizable.CacheSettingView.Title.refreshLibrary,
                            systemImage: "arrow.clockwise"
                        )
                        Spacer()
                        if isRefreshingLibrary {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isRefreshingLibrary)
                if refreshFailed {
                    Label(L10n.Localizable.ErrorView.Title.tryLater, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            } header: {
                Text(L10n.Localizable.CacheSettingView.Section.Title.storage)
            } footer: {
                Text(L10n.Localizable.CacheSettingView.Section.Footer.storage)
            }
            Section(L10n.Localizable.GeneralSettingView.Section.Title.caches) {
                Button {
                    store.send(.setNavigation(.clearCache))
                } label: {
                    HStack {
                        Text(L10n.Localizable.GeneralSettingView.Button.clearImageCaches)
                        Spacer()
                        if store.isClearingImages {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(store.diskImageCacheSize).foregroundStyle(.tint)
                        }
                    }
                    .foregroundColor(.primary)
                }
                .disabled(store.isClearingImages)
                .confirmationDialog(
                    message: L10n.Localizable.ConfirmationDialog.Title.clear,
                    unwrapping: $store.route,
                    case: \.clearCache
                ) {
                    Button(L10n.Localizable.ConfirmationDialog.Button.clear, role: .destructive) {
                        store.send(.clearWebImageCache)
                    }
                }
                Button {
                    clearText = true
                } label: {
                    LabeledContent(L10n.Localizable.Session.clearTranslations,
                                   value: ByteCountFormatter.string(fromByteCount: Int64(textBytes), countStyle: .file))
                }
                .disabled(textBytes == 0)
                .task { textBytes = await ReaderTranslationCache.shared.byteCount }
                .confirmationDialog(L10n.Localizable.Session.clearTranslations, isPresented: $clearText,
                                    titleVisibility: .visible) {
                    Button(L10n.Localizable.ConfirmationDialog.Button.clear, role: .destructive) {
                        Task {
                            do { try await ReaderTranslationCache.shared.clear() } catch { cacheError = true }
                            textBytes = await ReaderTranslationCache.shared.byteCount
                        }
                    }
                }
                .alert(L10n.Localizable.ErrorView.Title.tryLater, isPresented: $cacheError) {
                    Button(role: .cancel) {}
                }
            }
        }
        .appNavigationTitle(L10n.Localizable.Beta.downloads)
        .onAppear { store.send(.calculateWebImageDiskCache) }
        .task(id: isRefreshingLibrary) {
            guard !isRefreshingLibrary else { return }
            bytes = await CacheClient.live.items().reduce(Int64.zero) { $0 + $1.byteCount }
        }
    }
}

extension CacheImageQuality {
    var value: String {
        switch self {
        case .standard:
            return L10n.Localizable.CacheSettingView.Value.standard
        case .original:
            return L10n.Localizable.CacheSettingView.Value.original
        }
    }
}
