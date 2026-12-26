//
//  ToolbarItems.swift
//  EhPanda
//

import SwiftUI

extension View {
    func appNavigationTitle(_ title: String, isRoot: Bool = false) -> some View {
        modifier(AppNavigationTitle(title: title, isRoot: isRoot))
    }
}

private struct AppNavigationTitle: ViewModifier {
    @Environment(\.inSheet) private var inSheet
    @Environment(\.horizontalSizeClass) private var sizeClass
    let title: String
    let isRoot: Bool

    func body(content: Content) -> some View {
        let leading = DeviceUtil.isPad && !inSheet && sizeClass == .regular
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(isRoot && !inSheet && !leading ? .large : .inline)
            .toolbarRole(leading ? .editor : .automatic)
    }
}

struct CustomToolbarItem<Content: View>: ToolbarContent {
    private let placement: ToolbarItemPlacement
    private let tint: Color?
    private let disabled: Bool
    private let content: Content

    init(placement: ToolbarItemPlacement = .topBarTrailing,
         tint: Color? = nil, disabled: Bool = false,
         @ViewBuilder content: () -> Content
    ) {
        self.placement = placement
        self.tint = tint
        self.disabled = disabled
        self.content = content()
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: placement) {
            content
            .foregroundColor(tint)
            .disabled(disabled)
        }
    }
}

struct ToolbarFeaturesMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(L10n.Localizable.ToolbarItem.Button.more, systemImage: "ellipsis", content: content)
    }
}

struct GalleryDisplayPicker: View {
    @Binding var mode: ListDisplayMode

    private func icon(_ mode: ListDisplayMode) -> String {
        switch mode {
        case .detail: return "list.bullet.rectangle"
        case .waterfall: return "rectangle.grid.2x2"
        case .covers: return "square.grid.3x3"
        }
    }

    var body: some View {
        Picker(selection: $mode) {
            ForEach(ListDisplayMode.allCases) { option in
                Label(option.value, systemImage: icon(option)).tag(option)
            }
        } label: {
            Label(L10n.Localizable.AppearanceSettingView.Title.displayMode, systemImage: icon(mode))
        }
        .accessibilityIdentifier("gallery.displayMode")
    }
}

struct FiltersButton: View {
    var count = 0
    let action: () -> Void

    var body: some View {
        let title = L10n.Localizable.ToolbarItem.Button.filters
        Button(
            count > 0 ? "\(title) (\(count))" : title,
            systemImage: count == 0 ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill",
            action: action
        )
        .badge(count)
        .accessibilityIdentifier("gallery.filters")
    }
}

struct QuickSearchButton: View {
    let action: () -> Void

    var body: some View {
        Button(L10n.Localizable.Beta.manage, systemImage: "bookmark.square", action: action)
    }
}

struct GallerySearchOrderPicker: View {
    @Binding var selection: GallerySearchOrder

    private func symbol(_ option: GallerySearchOrder) -> String {
        switch option {
        case .site: "globe"
        case .rating: "star"
        case .pages: "doc.on.doc"
        case .title: "textformat"
        }
    }

    var body: some View {
        Picker(selection: $selection) {
            ForEach(GallerySearchOrder.allCases, id: \.self) { option in
                Label(option.label, systemImage: symbol(option)).tag(option)
            }
        } label: {
            Label(L10n.Localizable.Beta.batch, systemImage: "arrow.up.arrow.down")
        }
    }
}

struct JumpPageButton: View {
    let pageNumber: PageNumber
    let action: () -> Void

    var body: some View {
        Button(L10n.Localizable.ToolbarItem.Button.jumpPage, systemImage: "arrowshape.bounce.forward", action: action)
            .disabled(pageNumber.isSinglePage)
    }
}

struct FavoritesIndexMenu: View {
    private let user: User
    private let index: Int
    private let action: (Int) -> Void

    init(user: User, index: Int, action: @escaping (Int) -> Void) {
        self.user = user
        self.index = index
        self.action = action
    }

    var body: some View {
        Menu {
            ForEach(-1..<10) { index in
                Button {
                    action(index)
                } label: {
                    Text(user.getFavoriteCategory(index: index))
                    if index == self.index {
                        Image(systemSymbol: .checkmark)
                    }
                }
            }
        } label: {
            Label(L10n.Localizable.ToolbarItem.Button.favoriteCategory, systemSymbol: .dialLow)
                .symbolRenderingMode(.hierarchical)
        }
    }
}

struct ToplistsTypeMenu: View {
    private let type: ToplistsType
    private let action: (ToplistsType) -> Void

    init(type: ToplistsType, action: @escaping (ToplistsType) -> Void) {
        self.type = type
        self.action = action
    }

    var body: some View {
        Menu {
            ForEach(ToplistsType.allCases) { type in
                Button {
                    action(type)
                } label: {
                    Text(type.value)
                    if type == self.type {
                        Image(systemSymbol: .checkmark)
                    }
                }
            }
        } label: {
            Label(L10n.Localizable.ToolbarItem.Button.timeRange, systemSymbol: .dialLow)
                .symbolRenderingMode(.hierarchical)
        }
    }
}

struct SortOrderMenu: View {
    private let sortOrder: FavoritesSortOrder?
    private let action: (FavoritesSortOrder) -> Void

    init(sortOrder: FavoritesSortOrder?, action: @escaping (FavoritesSortOrder) -> Void) {
        self.sortOrder = sortOrder
        self.action = action
    }

    var body: some View {
        Menu {
            ForEach(FavoritesSortOrder.allCases) { order in
                Button {
                    action(order)
                } label: {
                    Text(order.value)
                    if order == sortOrder {
                        Image(systemSymbol: .checkmark)
                    }
                }
            }
        } label: {
            Label(L10n.Localizable.Books.sort, systemSymbol: .arrowUpArrowDown)
                .symbolRenderingMode(.hierarchical)
        }
    }
}
