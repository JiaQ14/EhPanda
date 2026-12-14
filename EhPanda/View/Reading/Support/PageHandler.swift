//
//  PageHandler.swift
//  EhPanda
//

import SwiftUI

final class PageHandler: ObservableObject {
    @Published var sliderValue: Float = 1

    private struct LayoutKey: Equatable {
        let count: Int
        let dual: Bool
        let cover: Bool
        let back: Bool
        let shift: Bool
        let wide: Set<Int>
    }
    private var cached: (LayoutKey, ReaderSpreads)?

    func spreads(count: Int, setting: Setting, landscape: Bool, wide: Set<Int>) -> ReaderSpreads {
        let dual = landscape && setting.enablesDualPageMode && setting.readingDirection != .vertical
        let key = LayoutKey(count: count, dual: dual, cover: setting.exceptCover,
                            back: setting.readerSingleBack, shift: setting.readerShift,
                            wide: dual && setting.readerSmart ? wide : [])
        if let cached, cached.0 == key { return cached.1 }
        let layout = ReaderSpreads(count: count, dual: dual, cover: key.cover, back: key.back,
                                   shift: key.shift, wide: key.wide)
        cached = (key, layout)
        return layout
    }
}
