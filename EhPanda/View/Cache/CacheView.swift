//
//  CacheView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct CacheView: View {
    @Bindable private var store: StoreOf<CacheReducer>
    @State private var isSearchPresented = false
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator
    private let embedsInNavigationStack: Bool
    @State private var showsDeleteAllConfirmation = false
    @State private var groupSheet: GroupSheet?

    private enum GroupSheet: Hashable, Identifiable {
        case manage
        case move(Set<String>)
        case organize

        var id: Self { self }
    }

    init(
        store: StoreOf<CacheReducer>,
        user: User,
        setting: Binding<Setting>,
        blurRadius: Double,
        tagTranslator: TagTranslator,
        embedsInNavigationStack: Bool = true
    ) {
        self.store = store
        self.user = user
        _setting = setting
        self.blurRadius = blurRadius
        self.tagTranslator = tagTranslator
        self.embedsInNavigationStack = embedsInNavigationStack
    }

    private var options: CacheDownloadOptions {
        .init(setting: setting)
    }

    private var filteredItems: [GalleryCacheItem] {
        store.filteredItems
    }

    private var groupTitle: String {
        switch store.groupFilter {
        case .all: return L10n.Localizable.CacheView.Title.cache
        case .ungrouped: return L10n.Localizable.DownloadGroups.ungrouped
        case .group(let id):
            return store.groups.groups.first(where: { $0.id == id })?.name
                ?? L10n.Localizable.CacheView.Title.cache
        }
    }

    private var orderedItems: [GalleryCacheItem] {
        filteredItems.sorted { $0.createdDate > $1.createdDate }
    }

    private var displayGalleries: [Gallery] {
        orderedItems.map { item in
            var gallery = item.gallery
            gallery.title = displayTitle(for: item)
            gallery.pageCount = item.pageCount
            return gallery
        }
    }

    private var listPresentations: [String: GalleryListPresentation] {
        Dictionary(uniqueKeysWithValues: orderedItems.map { item in
            (
                item.id,
                GalleryListPresentation(
                    coverURL: item.coverFileURL
                        ?? item.detail.coverURL
                        ?? item.gallery.coverURL,
                    status: listStatus(for: item),
                    actionRevision: cacheActionRevision
                )
            )
        })
    }

    var body: some View {
        navigationContent
            .adaptiveGalleryDetail(
                selection: $store.route.sending(\.setNavigation).detail,
                blurRadius: blurRadius
            ) { gid in
                GalleryDetailContainer(
                    gid: gid,
                    user: user,
                    setting: $setting,
                    blurRadius: blurRadius,
                    tagTranslator: tagTranslator
                )
            }
            .embeddedInNavigationStack(embedsInNavigationStack)
    }

    private var navigationContent: some View {
        Group {
            if store.items.isEmpty {
                ContentUnavailableView(
                    L10n.Localizable.CacheView.Empty.Title.cache,
                    systemImage: "square.and.arrow.down",
                    description: Text(L10n.Localizable.CacheView.Empty.Description.cache)
                )
            } else if filteredItems.isEmpty {
                if store.searchText.isEmpty {
                    ContentUnavailableView(
                        L10n.Localizable.DownloadGroups.empty,
                        systemImage: "folder"
                    )
                } else {
                    ContentUnavailableView.search(text: store.searchText)
                }
            } else {
                cacheList
            }
        }
        .navigationTitle(groupTitle)
        .gallerySearch(
            text: $store.searchText,
            isPresented: $isSearchPresented,
            tagTranslator: tagTranslator,
            setting: setting,
            prompt: Text(L10n.Localizable.CacheView.Search.Prompt.cache)
        )
        .toolbar { toolbarContent }
        .sheet(item: $groupSheet) { sheet in
            Group {
                switch sheet {
                case .manage:
                    DownloadGroupManagerView(store: store)
                case .move(let ids):
                    DownloadGroupMoveView(store: store, initialSelection: ids)
                case .organize:
                    DownloadGroupMoveView(store: store, initialSelection: nil)
                }
            }
            .autoBlur(radius: blurRadius)
            .tint(setting.accentColor)
        }
        .downloadGroupErrorAlert(Binding(
            get: { groupSheet == nil ? store.groupError : nil },
            set: { store.groupError = $0 }
        ))
        .confirmationDialog(
            L10n.Localizable.CacheView.Confirmation.DeleteAll.title,
            isPresented: $showsDeleteAllConfirmation,
            titleVisibility: .visible
        ) {
            Button(
                L10n.Localizable.CacheView.Button.deleteAll,
                role: .destructive
            ) {
                store.send(.deleteAll)
            }
        } message: {
            Text(L10n.Localizable.CacheView.Confirmation.DeleteAll.message)
        }
        .onAppear {
            store.send(.onAppear(
                options,
                resumesAutomatically: setting.cacheResumesAutomatically
            ))
        }
    }

    private var cacheList: some View {
        GenericList(
            galleries: displayGalleries,
            setting: setting,
            translationRevision: tagTranslator.renderRevision,
            datasetIdentity: AnyHashable(store.groupFilter),
            presentations: listPresentations,
            actionsProvider: listActions,
            pageNumber: nil,
            loadingState: .idle,
            footerLoadingState: .idle,
            navigateAction: { store.send(.openDetail($0)) },
            translateAction: {
                tagTranslator.lookup(
                    word: $0,
                    returnOriginal: !setting.translatesTags
                )
            }
        )
        .environment(
            \.galleryContextMenuConfiguration,
            .downloadsOnly(
                user: user,
                setting: setting,
                blurRadius: blurRadius,
                tagTranslator: tagTranslator
            )
        )
    }

    private func displayTitle(for item: GalleryCacheItem) -> String {
        if setting.displaysJapaneseTitle,
           let title = item.detail.jpnTitle,
           !title.isEmpty
        {
            return title
        }
        return item.detail.title.isEmpty ? item.gallery.title : item.detail.title
    }

    private func listStatus(for item: GalleryCacheItem) -> GalleryListStatus {
        let pages = L10n.Localizable.CacheView.Value.pages(
            "\(item.cachedPageCount)",
            "\(item.pageCount)"
        )
        let detailText = item.byteCount > 0
            ? [
                pages,
                ByteCountFormatter.string(
                    fromByteCount: item.byteCount,
                    countStyle: .file
                )
            ].joined(separator: "  ")
            : pages

        return GalleryListStatus(
            text: item.status.value,
            detailText: detailText,
            message: item.status == .failed ? item.errorDescription : nil,
            systemImage: statusSymbol(for: item.status),
            tone: statusTone(for: item.status),
            progress: item.isComplete ? nil : item.progress
        )
    }

    private var cacheActionRevision: AnyHashable {
        AnyHashable([
            setting.cacheImageQuality.rawValue,
            setting.cacheConcurrentDownloads,
            setting.cacheAllowsCellularAccess ? 1 : 0,
            setting.bypassesSNIFiltering ? 1 : 0,
            store.hasLoadedGroups ? 1 : 0,
            store.isSavingGroups ? 1 : 0
        ])
    }

    private func listActions(for gid: String) -> [GalleryListAction] {
        guard let item = store.items.first(where: { $0.id == gid }) else {
            return []
        }

        var actions = [GalleryListAction]()
        if item.status.isActive {
            actions.append(
                GalleryListAction(
                    title: L10n.Localizable.CacheView.Button.pause,
                    systemImage: "pause.fill",
                    role: .normal,
                    edge: .leading,
                    tint: .orange,
                    action: { store.send(.pause(gid)) }
                )
            )
        } else if !item.isComplete {
            actions.append(
                GalleryListAction(
                    title: item.status == .failed
                        ? L10n.Localizable.CacheView.Button.retry
                        : L10n.Localizable.CacheView.Button.resume,
                    systemImage: item.status == .failed
                        ? "arrow.clockwise"
                        : "play.fill",
                    role: .normal,
                    edge: .leading,
                    tint: .green,
                    action: { store.send(.resume(gid, options)) }
                )
            )
        }

        if store.hasLoadedGroups && !store.isSavingGroups {
            actions.append(
                GalleryListAction(
                    title: L10n.Localizable.DownloadGroups.move,
                    systemImage: "folder",
                    role: .normal,
                    edge: .leading,
                    tint: .accent,
                    action: { groupSheet = .move([gid]) }
                )
            )
        }

        actions.append(
            GalleryListAction(
                title: L10n.Localizable.CacheView.Button.delete,
                systemImage: "trash",
                role: .destructive,
                edge: .trailing,
                tint: .red,
                action: { store.send(.delete(gid)) }
            )
        )
        return actions
    }

    private func statusSymbol(for status: GalleryCacheStatus) -> String {
        switch status {
        case .queued:
            return "clock"
        case .resolving:
            return "link"
        case .downloading:
            return "arrow.down.circle.fill"
        case .paused:
            return "pause.circle.fill"
        case .completed:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        }
    }

    private func statusTone(
        for status: GalleryCacheStatus
    ) -> GalleryListStatusTone {
        switch status {
        case .completed:
            return .success
        case .failed:
            return .failure
        case .paused:
            return .warning
        case .queued, .resolving, .downloading:
            return .accent
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker(L10n.Localizable.DownloadGroups.filter, selection: $store.groupFilter) {
                    Text(L10n.Localizable.DownloadGroups.all).tag(DownloadGroupFilter.all)
                    Text(L10n.Localizable.DownloadGroups.ungrouped).tag(DownloadGroupFilter.ungrouped)
                    ForEach(store.groups.groups) { group in
                        Text(group.name).tag(DownloadGroupFilter.group(group.id))
                    }
                }
                Divider()
                Button {
                    groupSheet = .manage
                } label: {
                    Label(L10n.Localizable.DownloadGroups.manage, systemImage: "folder.badge.gearshape")
                }
            } label: {
                Image(systemName: "folder")
            }
            .disabled(!store.hasLoadedGroups)
            .accessibilityLabel(L10n.Localizable.DownloadGroups.filter)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    groupSheet = .organize
                } label: {
                    Label(L10n.Localizable.DownloadGroups.organize, systemImage: "checklist")
                }
                .disabled(!store.hasLoadedGroups || filteredItems.isEmpty)

                Divider()
                Button {
                    store.send(.resumeAll(options))
                } label: {
                    Label(L10n.Localizable.CacheView.Button.resumeAll, systemImage: "play.fill")
                }
                .disabled(!store.items.contains(where: { !$0.isComplete && !$0.status.isActive }))

                Button {
                    store.send(.pauseAll)
                } label: {
                    Label(L10n.Localizable.CacheView.Button.pauseAll, systemImage: "pause.fill")
                }
                .disabled(!store.items.contains(where: \.status.isActive))

                Divider()

                Button(role: .destructive) {
                    showsDeleteAllConfirmation = true
                } label: {
                    Label(L10n.Localizable.CacheView.Button.deleteAll, systemImage: "trash")
                }
                .disabled(store.items.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(L10n.Localizable.CacheView.Button.more)
        }
    }
}

struct DownloadGroupManagerView: View {
    @Bindable var store: StoreOf<CacheReducer>
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var editedGroup: DownloadGroup?
    @State private var editedName = ""
    @State private var deletedGroup: DownloadGroup?

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.Localizable.DownloadGroups.create) {
                    HStack {
                        TextField(L10n.Localizable.DownloadGroups.name, text: $newName)
                            .onSubmit(createGroup)
                        Button(action: createGroup) {
                            Image(systemName: "plus.circle.fill")
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel(L10n.Localizable.DownloadGroups.create)
                        .buttonStyle(.borderless)
                    }
                }
                Section {
                    ForEach(store.groups.groups) { group in
                        HStack {
                            Label(group.name, systemImage: "folder")
                            Spacer()
                            Text(store.items.filter { store.groups.assignments[$0.id] == group.id }.count.formatted())
                                .foregroundStyle(.secondary)
                            Menu {
                                Button {
                                    editedName = group.name
                                    editedGroup = group
                                } label: {
                                    Label(L10n.Localizable.DownloadGroups.rename, systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    deletedGroup = group
                                } label: {
                                    Label(L10n.Localizable.DownloadGroups.delete, systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .accessibilityLabel(group.name)
                        }
                    }
                }
            }
            .disabled(store.isSavingGroups)
            .alert(L10n.Localizable.DownloadGroups.rename, isPresented: Binding(
                get: { editedGroup != nil },
                set: { if !$0 { editedGroup = nil } }
            )) {
                TextField(L10n.Localizable.DownloadGroups.name, text: $editedName)
                Button(L10n.Localizable.DownloadGroups.save) {
                    if let editedGroup { store.send(.mutateGroups(.rename(editedGroup.id, editedName))) }
                }
                Button(L10n.Localizable.NavigationEditor.Button.cancel, role: .cancel) { }
            }
            .confirmationDialog(L10n.Localizable.DownloadGroups.delete, isPresented: Binding(
                get: { deletedGroup != nil },
                set: { if !$0 { deletedGroup = nil } }
            ), titleVisibility: .visible) {
                Button(L10n.Localizable.DownloadGroups.delete, role: .destructive) {
                    if let deletedGroup { store.send(.mutateGroups(.delete(deletedGroup.id))) }
                }
            } message: {
                Text(L10n.Localizable.DownloadGroups.deleteMessage)
            }
            .navigationTitle(L10n.Localizable.DownloadGroups.manage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.Localizable.EhSettingView.ToolbarItem.Button.done) { dismiss() }
                }
            }
        }
        .downloadGroupErrorAlert($store.groupError)
    }

    private func createGroup() {
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !store.isSavingGroups else { return }
        store.send(.mutateGroups(.create(UUID(), newName)))
        newName = ""
    }
}

struct DownloadGroupMoveView: View {
    @Bindable var store: StoreOf<CacheReducer>
    let initialSelection: Set<String>?
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()

    private var items: [GalleryCacheItem] {
        store.filteredItems.sorted { $0.createdDate > $1.createdDate }
    }

    var body: some View {
        NavigationStack {
            Group {
                if initialSelection != nil {
                    List { destinations }
                } else {
                    List(items, selection: $selection) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.displayTitle).lineLimit(2)
                            if let id = store.groups.assignments[item.id],
                               let group = store.groups.groups.first(where: { $0.id == id }) {
                                Text(group.name).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .tag(item.id)
                    }
                    .environment(\.editMode, .constant(.active))
                }
            }
            .navigationTitle(L10n.Localizable.DownloadGroups.move)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Localizable.NavigationEditor.Button.cancel) { dismiss() }
                }
                if initialSelection == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            selection = Set(items.map(\.id))
                        } label: {
                            Image(systemName: "checkmark.circle")
                        }
                        .accessibilityLabel(L10n.Localizable.DownloadGroups.selectAll)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Menu { destinations } label: {
                            Label(L10n.Localizable.DownloadGroups.move, systemImage: "folder")
                        }
                        .disabled(selection.isEmpty || store.isSavingGroups)
                    }
                }
            }
        }
        .downloadGroupErrorAlert($store.groupError)
        .onChange(of: store.items.map(\.id)) { _, ids in
            selection.formIntersection(ids)
        }
    }

    @ViewBuilder private var destinations: some View {
        Button(L10n.Localizable.DownloadGroups.ungrouped) { move(to: nil) }
        ForEach(store.groups.groups) { group in
            Button(group.name) { move(to: group.id) }
        }
    }

    private func move(to groupID: UUID?) {
        let ids = (initialSelection ?? selection).intersection(store.items.map(\.id))
        guard !ids.isEmpty, !store.isSavingGroups else { return }
        store.send(.mutateGroups(.assign(ids, groupID)))
        dismiss()
    }
}

private extension View {
    func downloadGroupErrorAlert(_ error: Binding<DownloadGroupError?>) -> some View {
        alert(L10n.Localizable.DownloadGroups.Error.title, isPresented: Binding(
            get: { error.wrappedValue != nil },
            set: { if !$0 { error.wrappedValue = nil } }
        )) {
            Button(L10n.Localizable.EhSettingView.ToolbarItem.Button.done) { error.wrappedValue = nil }
        } message: {
            Text(error.wrappedValue?.message ?? "")
        }
    }
}

struct CacheView_Previews: PreviewProvider {
    static var previews: some View {
        CacheView(
            store: .init(initialState: .init(), reducer: CacheReducer.init),
            user: .init(),
            setting: .constant(.init()),
            blurRadius: 0,
            tagTranslator: .init()
        )
    }
}
