//
//  ReadingSettingView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct ReadingSettingView: View {
    @Environment(\.inSheet) private var inSheet
    @Binding var setting: Setting
    var scope: Binding<Bool>?
    var reset: (() -> Void)?
    private typealias Strings = L10n.Localizable.Beta
    private typealias Modes = L10n.Localizable.ReadingView.TextMode

    var body: some View {
        Form {
            if let scope {
                Picker(Strings.book, selection: scope) {
                    Text(Strings.global).tag(false)
                    Text(Strings.book).tag(true)
                }.pickerStyle(.segmented)
            }
            Section {
                ReaderDirectionPicker(direction: $setting.readingDirection)
                Picker(selection: $setting.prefetchLimit) {
                    ForEach(Array(stride(from: 6, through: 18, by: 4)), id: \.self) { value in
                        Text(L10n.Localizable.Common.Value.pages("\(value)")).tag(value)
                    }
                } label: {
                    Label(L10n.Localizable.ReadingSettingView.Title.preloadLimit, systemImage: "square.stack")
                }
                .pickerStyle(.menu)
                if !DeviceUtil.isPad {
                    Toggle(L10n.Localizable.ReadingSettingView.Title.enablesLandscape,
                           systemImage: "rotate.right", isOn: $setting.enablesLandscape)
                }
            }
            Section(L10n.Localizable.ReadingSettingView.Section.Title.appearance) {
                LabeledContent {
                    HStack(spacing: 8) {
                        ForEach(ReaderBackdrop.allCases, id: \.self) { paper in
                            Button { setting.readerPaper = paper } label: {
                                Circle().fill(Color(uiColor: paper.color))
                                    .overlay(Circle().stroke(.secondary))
                                    .frame(width: 26, height: 26)
                                    .padding(3)
                                    .overlay { if setting.readerPaper == paper { Circle().stroke(.tint, lineWidth: 2) } }
                            }.buttonStyle(.plain).accessibilityLabel(Text(paper.rawValue))
                        }
                    }
                } label: {
                    Label(Strings.paper, systemImage: "paintpalette")
                }
                Toggle(Strings.awake, systemImage: "sun.max", isOn: $setting.readerAwake)
                Picker(selection: $setting.readerCrop) {
                    Text(Modes.off).tag(ReaderCrop.off)
                    Text(Strings.light).tag(ReaderCrop.light)
                    Text(Strings.standard).tag(ReaderCrop.standard)
                } label: {
                    Label(Strings.crop, systemImage: "crop")
                }
                Toggle(
                    L10n.Localizable.ReadingSettingView.Title.avoidsStatusBar, systemImage: "rectangle.topthird.inset.filled",
                    isOn: $setting.avoidsStatusBarInVerticalMode
                )
                .disabled(setting.readingDirection != .vertical)
                Picker(selection: $setting.contentDividerHeight) {
                    ForEach(Array(stride(from: 0, through: 20, by: 5)), id: \.self) { value in
                        Text("\(value)pt").tag(Double(value))
                    }
                } label: {
                    Label(L10n.Localizable.ReadingSettingView.Title.separatorHeight, systemImage: "arrow.up.and.down")
                }
                .pickerStyle(.menu)
                .disabled(setting.readingDirection != .vertical)
            }
            Section {
                Toggle(L10n.Localizable.ReadingView.ToolbarItem.Title.dualPageMode,
                       systemImage: "rectangle.split.2x1", isOn: $setting.enablesDualPageMode)
                if setting.enablesDualPageMode {
                    Group {
                        Toggle(L10n.Localizable.ReadingView.ToolbarItem.Title.exceptTheCover, isOn: $setting.exceptCover)
                        Toggle(Strings.back, isOn: $setting.readerSingleBack)
                        Toggle(Strings.spread, isOn: $setting.readerSmart)
                        Toggle(Strings.shift, isOn: $setting.readerShift)
                    }
                    .padding(.leading, 32)
                }
            }
            Section(L10n.Localizable.ReadingView.TextMode.translate) {
                ReaderTextPicker(mode: $setting.readerMode)
                ReaderLanguagePicker(target: $setting.readerTarget)
            }
            Section(L10n.Localizable.Beta.gestures) {
                Toggle(L10n.Localizable.Beta.swipeBook, systemImage: "hand.draw", isOn: $setting.readerSwipe)
                ScaleFactorRow(
                    scaleFactor: $setting.maximumScaleFactor, symbol: "plus.magnifyingglass",
                    labelContent: L10n.Localizable.ReadingSettingView.Title.maximumScaleFactor,
                    minFactor: 1.5, maxFactor: 10
                )
                ScaleFactorRow(
                    scaleFactor: $setting.doubleTapScaleFactor, symbol: "hand.tap",
                    labelContent: L10n.Localizable.ReadingSettingView.Title.doubleTapScaleFactor,
                    minFactor: 1.5, maxFactor: 5
                )
            }
            if scope?.wrappedValue == true, let reset {
                Button(Strings.follow, systemImage: "arrow.counterclockwise", action: reset)
            }
        }
        .appNavigationTitle(inSheet
            ? L10n.Localizable.ReadingView.ToolbarItem.Button.readingSetting
            : L10n.Localizable.ReadingSettingView.Title.reading)
    }
}

private struct ScaleFactorRow: View {
    @Binding var scaleFactor: Double
    let symbol: String
    let labelContent: String
    let minFactor: Double
    let maxFactor: Double

    var body: some View {
        VStack {
            HStack {
                Label(labelContent, systemImage: symbol)
                Spacer()
                Text("\(scaleFactor.roundedString())x").foregroundStyle(.tint)
            }
            Slider(
                value: $scaleFactor, in: minFactor...maxFactor, step: 0.5,
                minimumValueLabel: Text("\(minFactor.roundedString())x")
                    .fontWeight(.medium).font(.callout),
                maximumValueLabel: Text("\(maxFactor.roundedString())x")
                    .fontWeight(.medium).font(.callout),
                label: { Text(labelContent) }
            )
            .labelsHidden()
        }
        .padding(.vertical, 10)
    }
}

private extension Double {
    func roundedString() -> String {
        roundedString(with: 1)
    }

    func roundedString(with places: Int) -> String {
        String(format: "%.\(places)f", self)
    }
}

struct ReadingSettingView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            ReadingSettingView(setting: .constant(.init()))
        }
    }
}
