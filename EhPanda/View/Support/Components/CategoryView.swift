//
//  CategoryView.swift
//  EhPanda
//

import SwiftUI

// MARK: CategoryLabel
struct CategoryLabel: View {
    let gallery: Gallery

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(gallery.color.opacity(0.8))
                .frame(width: 7, height: 7)
            Text(gallery.category.value)
                .fontWeight(.medium)
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: CategoryView
struct CategoryView: View {
    private let bindings: [Binding<Bool>]

    private let gridItems = [
        GridItem(.adaptive(minimum: DeviceUtil.isPadWidth ? 100 : 80, maximum: 100))
    ]
    private var tuples: [(Binding<Bool>, Category)] {
        Category.allFiltersCases.enumerated().map { value in
            (bindings[value.offset], value.element)
        }
    }

    init?(bindings: [Binding<Bool>]) {
        guard bindings.count == 10 else { return nil }
        self.bindings = bindings
    }

    var body: some View {
        LazyVGrid(columns: gridItems) {
            ForEach(tuples, id: \.1) { isFiltered, category in
                CategoryCell(isFiltered: isFiltered, category: category)
            }
        }
        .padding(.vertical)
    }
}

// MARK: CategoryCell
private struct CategoryCell: View {
    @Binding private var isFiltered: Bool
    private let category: Category

    init(isFiltered: Binding<Bool>, category: Category) {
        _isFiltered = isFiltered
        self.category = category
    }

    var body: some View {
        ZStack {
            Rectangle()
                .foregroundColor(isFiltered ? category.color.opacity(0.3) : category.color)
            Text(category.value).bold().foregroundStyle(.white)
                .padding(.vertical, 5).lineLimit(1)
        }
        .onTapGesture {
            isFiltered.toggle()
            HapticsUtil.generateFeedback(style: .soft)
        }
        .cornerRadius(5)
    }
}
