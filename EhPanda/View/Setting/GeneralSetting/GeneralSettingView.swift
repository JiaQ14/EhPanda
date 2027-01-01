//
//  GeneralSettingView.swift
//  EhPanda
//

import SwiftUI
import FilePicker
import ComposableArchitecture

struct GeneralSettingView: View {
    @Bindable private var store: StoreOf<GeneralSettingReducer>
    private let tagTranslatorLoadingState: LoadingState
    private let tagTranslatorEmpty: Bool
    private let tagTranslatorHasCustomTranslations: Bool
    @Binding private var enablesTagsExtension: Bool
    @Binding private var translatesTags: Bool
    @Binding private var showsTagsSearchSuggestion: Bool
    @Binding private var showsImagesInTags: Bool
    @Binding private var redirectsLinksToSelectedHost: Bool
    @Binding private var detectsLinksFromClipboard: Bool
    @State private var showFilters = false

    init(
        store: StoreOf<GeneralSettingReducer>,
        tagTranslatorLoadingState: LoadingState, tagTranslatorEmpty: Bool,
        tagTranslatorHasCustomTranslations: Bool, enablesTagsExtension: Binding<Bool>,
        translatesTags: Binding<Bool>, showsTagsSearchSuggestion: Binding<Bool>,
        showsImagesInTags: Binding<Bool>, redirectsLinksToSelectedHost: Binding<Bool>,
        detectsLinksFromClipboard: Binding<Bool>
    ) {
        self.store = store
        self.tagTranslatorLoadingState = tagTranslatorLoadingState
        self.tagTranslatorEmpty = tagTranslatorEmpty
        self.tagTranslatorHasCustomTranslations = tagTranslatorHasCustomTranslations
        _enablesTagsExtension = enablesTagsExtension
        _translatesTags = translatesTags
        _showsTagsSearchSuggestion = showsTagsSearchSuggestion
        _showsImagesInTags = showsImagesInTags
        _redirectsLinksToSelectedHost = redirectsLinksToSelectedHost
        _detectsLinksFromClipboard = detectsLinksFromClipboard
    }

    private var language: String {
        Locale.current.language.languageCode.map(\.identifier).flatMap(Locale.current.localizedString(forLanguageCode:))
        ?? L10n.Localizable.GeneralSettingView.Value.defaultLanguageDescription
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Text(L10n.Localizable.GeneralSettingView.Title.language)
                    Spacer()
                    Button(language) {
                        store.send(.navigateToSystemSetting)
                    }
                    .foregroundStyle(.tint)
                }
                Button(L10n.Localizable.Refine.defaults) { showFilters = true }
                    .foregroundStyle(.primary).withArrow()
            }
            Section(L10n.Localizable.GeneralSettingView.Section.Title.tags) {
                HStack {
                    Text(L10n.Localizable.GeneralSettingView.Title.enablesTagsExtension)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ZStack {
                        Image(systemSymbol: .exclamationmarkTriangleFill)
                            .foregroundStyle(.yellow)
                            .opacity(
                                translatesTags && tagTranslatorEmpty
                                && tagTranslatorLoadingState != .loading ? 1 : 0
                            )
                        ProgressView()
                            .tint(nil)
                            .opacity(tagTranslatorLoadingState == .loading ? 1 : 0)
                    }

                    Toggle("", isOn: $enablesTagsExtension)
                        .frame(width: 50)
                        .padding(.leading, 20)
                }
                if enablesTagsExtension {
                    Toggle(L10n.Localizable.GeneralSettingView.Title.translatesTags, isOn: $translatesTags)
                    Toggle(
                        L10n.Localizable.GeneralSettingView.Title.showsTagsSearchSuggestion,
                        isOn: $showsTagsSearchSuggestion
                    )
                    Toggle(L10n.Localizable.GeneralSettingView.Title.showsImagesInTags, isOn: $showsImagesInTags)
                }
                FilePicker(
                    types: [.json], allowMultiple: false,
                    title: L10n.Localizable.GeneralSettingView.Button.importCustomTranslations
                ) { urls in
                    if let url = urls.first {
                        store.send(.onTranslationsFilePicked(url))
                    }
                }
                if tagTranslatorHasCustomTranslations {
                    Button(
                        L10n.Localizable.GeneralSettingView.Button.removeCustomTranslations,
                        role: .destructive, action: { store.send(.setNavigation(.removeCustomTranslations)) }
                    )
                    .confirmationDialog(
                        message: L10n.Localizable.ConfirmationDialog.Title.removeCustomTranslations,
                        unwrapping: $store.route,
                        case: \.removeCustomTranslations
                    ) {
                        Button(L10n.Localizable.ConfirmationDialog.Button.remove, role: .destructive) {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                store.send(.onRemoveCustomTranslations)
                            }
                        }
                    }
                }
            }
            Section(L10n.Localizable.GeneralSettingView.Section.Title.navigation) {
                Toggle(
                    L10n.Localizable.GeneralSettingView.Title.redirectsLinksToTheSelectedHost,
                    isOn: $redirectsLinksToSelectedHost
                )
                Toggle(
                    L10n.Localizable.GeneralSettingView.Title.detectsLinksFromClipboard,
                    isOn: $detectsLinksFromClipboard
                )
            }
        }
        .animation(.default, value: tagTranslatorHasCustomTranslations)
        .animation(.default, value: tagTranslatorLoadingState)
        .animation(.default, value: enablesTagsExtension)
        .animation(.default, value: tagTranslatorEmpty)
        .sheet(isPresented: $showFilters) { DefaultFiltersView() }
        .appNavigationTitle(L10n.Localizable.Beta.browse)
    }

}

struct SystemSettings: View {
    @Binding var enablesSystemContentSearch: Bool
    @Binding var displaysCoversInSystemSearch: Bool
    @Binding var enablesVisualSearch: Bool
    @Binding var visualUploadHost: GalleryHost?
    let host: GalleryHost
    @State private var pendingHost: GalleryHost?

    var body: some View {
        Form {
            Section {
                Toggle(
                    L10n.Localizable.GeneralSettingView.Title.enablesSystemContentSearch,
                    isOn: $enablesSystemContentSearch
                )
                if enablesSystemContentSearch {
                    Toggle(
                        L10n.Localizable.GeneralSettingView.Title.displaysCoversInSystemSearch,
                        isOn: $displaysCoversInSystemSearch
                    )
                }
            } header: {
                Text(L10n.Localizable.GeneralSettingView.Section.Title.siriAndSystemSearch)
            } footer: {
                Text(L10n.Localizable.GeneralSettingView.Description.systemSearchPrivacy)
            }
            Section {
                Toggle(L10n.Localizable.GeneralSettingView.Title.enablesVisualSearch, isOn: $enablesVisualSearch)
                if enablesVisualSearch {
                    Toggle(L10n.Localizable.Visual.online, isOn: Binding(
                        get: { visualUploadHost == host },
                        set: { enabled in
                            if enabled { pendingHost = host } else { visualUploadHost = nil }
                        }
                    ))
                }
            } footer: {
                Text(L10n.Localizable.Visual.privacy(host.rawValue))
            }
        }
        .alert(L10n.Localizable.Visual.allow(host.rawValue), isPresented: Binding(
            get: { pendingHost != nil },
            set: { if !$0 { pendingHost = nil } }
        ), presenting: pendingHost) { selected in
            Button(L10n.Localizable.Visual.confirm) {
                if enablesVisualSearch && selected == host { visualUploadHost = selected }
            }
            Button(role: .cancel) {}
        } message: { selected in
            Text(L10n.Localizable.Visual.consent(selected.rawValue))
        }
        .appNavigationTitle(L10n.Localizable.Beta.system)
    }
}

struct PrivacySettings: View {
    @Bindable var store: StoreOf<GeneralSettingReducer>
    @Binding var autoLockPolicy: AutoLockPolicy
    @Binding var backgroundBlurRadius: Double
    private enum History {
        case search, browsing

        var title: String {
            self == .search ? L10n.Localizable.Beta.clearSearch : L10n.Localizable.Beta.clearBrowsing
        }
    }
    @State private var confirmation: History?
    private var privateMode: Binding<Bool> {
        Bindable(BrowsingSession.shared).isPrivate
    }

    var body: some View {
        Form {
            Section {
                Toggle(L10n.Localizable.Session.privateMode, systemImage: "eye.slash", isOn: privateMode)
            } footer: {
                Text(L10n.Localizable.Session.notice)
            }
            Section(L10n.Localizable.GeneralSettingView.Section.Title.security) {
                HStack {
                    Picker(
                        L10n.Localizable.GeneralSettingView.Title.autoLock,
                        selection: $autoLockPolicy
                    ) {
                        ForEach(AutoLockPolicy.allCases) { policy in
                            Text(policy.value).tag(policy)
                        }
                    }
                    .pickerStyle(.menu)
                    if store.passcodeNotSet && autoLockPolicy != .never {
                        Image(systemSymbol: .exclamationmarkTriangleFill).foregroundStyle(.yellow)
                    }
                }
                VStack(alignment: .leading) {
                    Text(L10n.Localizable.GeneralSettingView.Title.backgroundBlurRadius)
                    HStack {
                        Image(systemSymbol: .eye)
                        Slider(value: $backgroundBlurRadius, in: 0...100, step: 10)
                        Image(systemSymbol: .eyeSlash)
                    }
                }
            }
            Section {
                Button(L10n.Localizable.Beta.clearBrowsing, role: .destructive) {
                    confirmation = .browsing
                }
                Button(L10n.Localizable.Beta.clearSearch, role: .destructive) {
                    confirmation = .search
                }
            }
        }
        .onAppear { store.send(.checkPasscodeSetting) }
        .appNavigationTitle(L10n.Localizable.Beta.privacy)
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            Button(L10n.Localizable.ConfirmationDialog.Button.clear, role: .destructive) {
                store.send(action == .search ? .clearSearch : .clearBrowsing)
            }
        }
    }
}

struct GeneralSettingView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            GeneralSettingView(
                store: .init(initialState: .init(), reducer: GeneralSettingReducer.init),
                tagTranslatorLoadingState: .idle,
                tagTranslatorEmpty: false,
                tagTranslatorHasCustomTranslations: false,
                enablesTagsExtension: .constant(false),
                translatesTags: .constant(false),
                showsTagsSearchSuggestion: .constant(false),
                showsImagesInTags: .constant(false),
                redirectsLinksToSelectedHost: .constant(false),
                detectsLinksFromClipboard: .constant(false)
            )
        }
    }
}
