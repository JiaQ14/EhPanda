//
//  ControlPanel.swift
//  EhPanda
//

import SwiftUI
import Kingfisher
import Translation
import VisionKit

// MARK: ControlPanel
struct ControlPanel: View {
    @Binding private var showsPanel: Bool
    @Binding private var showsSliderPreview: Bool
    @Binding private var sliderValue: Float
    @Binding private var setting: Setting
    @Binding private var textMode: ReaderTextMode
    @Binding private var targetLanguage: String
    @Binding private var autoPlayPolicy: AutoPlayPolicy

    private let range: ClosedRange<Float>
    private let previewURLs: [Int: URL]
    private let previewRevision: UUID?
    let showPages: () -> Void
    let bookmarked: Bool
    private let dismissAction: () -> Void
    private let navigateSettingAction: () -> Void
    private let reloadAllImagesAction: () -> Void
    private let retryAllFailedImagesAction: () -> Void
    private let fetchPreviewURLsAction: (Int) -> Void

    init(
        showsPanel: Binding<Bool>, showsSliderPreview: Binding<Bool>, sliderValue: Binding<Float>,
        setting: Binding<Setting>, textMode: Binding<ReaderTextMode>, targetLanguage: Binding<String>,
        autoPlayPolicy: Binding<AutoPlayPolicy>,
        range: ClosedRange<Float>, previewURLs: [Int: URL], previewRevision: UUID? = nil,
        showPages: @escaping () -> Void, bookmarked: Bool,
        dismissAction: @escaping () -> Void,
        navigateSettingAction: @escaping () -> Void,
        reloadAllImagesAction: @escaping () -> Void,
        retryAllFailedImagesAction: @escaping () -> Void,
        fetchPreviewURLsAction: @escaping (Int) -> Void
    ) {
        _showsPanel = showsPanel
        _showsSliderPreview = showsSliderPreview
        _sliderValue = sliderValue
        _setting = setting
        _textMode = textMode
        _targetLanguage = targetLanguage
        _autoPlayPolicy = autoPlayPolicy
        self.range = range
        self.showPages = showPages
        self.bookmarked = bookmarked
        self.previewURLs = previewURLs
        self.previewRevision = previewRevision
        self.dismissAction = dismissAction
        self.navigateSettingAction = navigateSettingAction
        self.reloadAllImagesAction = reloadAllImagesAction
        self.retryAllFailedImagesAction = retryAllFailedImagesAction
        self.fetchPreviewURLsAction = fetchPreviewURLsAction
    }

    private var title: String {
        ["\(max(Int(sliderValue), 1))", "\(Int(range.upperBound))"].joined(separator: " / ")
    }

    var body: some View {
        GeometryReader { geometry in
            panel(windowControlsInset: DeviceUtil.isPad ? geometry.containerCornerInsets.topLeading.width : 0)
        }
    }

    private func panel(windowControlsInset: CGFloat) -> some View {
        VStack {
            UpperPanel(
                title: title,
                showPages: showPages, bookmarked: bookmarked,
                setting: $setting,
                textMode: $textMode, targetLanguage: $targetLanguage,
                autoPlayPolicy: $autoPlayPolicy,
                dismissAction: dismissAction,
                navigateSettingAction: navigateSettingAction,
                reloadAllImagesAction: reloadAllImagesAction,
                retryAllFailedImagesAction: retryAllFailedImagesAction
            )
            .padding(.leading, windowControlsInset)
            .offset(y: showsPanel ? 0 : -50)
            Spacer()
            if range.upperBound > range.lowerBound {
                LowerPanel(
                    showsSliderPreview: $showsSliderPreview,
                    sliderValue: $sliderValue, previewURLs: previewURLs, previewRevision: previewRevision, range: range,
                    isReversed: setting.readingDirection == .rightToLeft,
                    fetchPreviewURLsAction: fetchPreviewURLsAction
                )
                .animation(.default, value: showsSliderPreview)
                .offset(y: showsPanel ? 0 : 50)
            }
        }
        .opacity(showsPanel ? 1 : 0).disabled(!showsPanel)
    }
}

// MARK: UpperPanel
private struct UpperPanel: View {
    @Environment(\.windowSize) private var windowSize
    @Binding private var setting: Setting
    @Binding private var textMode: ReaderTextMode
    @Binding private var targetLanguage: String
    @Binding private var autoPlayPolicy: AutoPlayPolicy

    private let title: String
    private let showPages: () -> Void
    private let bookmarked: Bool
    private let dismissAction: () -> Void
    private let navigateSettingAction: () -> Void
    private let reloadAllImagesAction: () -> Void
    private let retryAllFailedImagesAction: () -> Void

    init(
        title: String,
        showPages: @escaping () -> Void, bookmarked: Bool,
        setting: Binding<Setting>,
        textMode: Binding<ReaderTextMode>, targetLanguage: Binding<String>,
        autoPlayPolicy: Binding<AutoPlayPolicy>,
        dismissAction: @escaping () -> Void,
        navigateSettingAction: @escaping () -> Void,
        reloadAllImagesAction: @escaping () -> Void,
        retryAllFailedImagesAction: @escaping () -> Void
    ) {
        self.title = title
        self.showPages = showPages
        self.bookmarked = bookmarked
        _setting = setting
        _textMode = textMode
        _targetLanguage = targetLanguage
        _autoPlayPolicy = autoPlayPolicy
        self.dismissAction = dismissAction
        self.navigateSettingAction = navigateSettingAction
        self.reloadAllImagesAction = reloadAllImagesAction
        self.retryAllFailedImagesAction = retryAllFailedImagesAction
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                HStack(spacing: 16) {
                    closeButton
                    pageCounter
                }
                Spacer()
                tools
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    closeButton
                    Spacer()
                    tools
                }
                pageCounter
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .background(Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private var closeButton: some View {
        Button(action: dismissAction) {
            Image(systemSymbol: .xmark)
                .font(.title2)
                .frame(width: 44, height: 44)
        }
        .glassEffect(.regular.interactive())
    }

    @Environment(\.readerCommands) private var commands

    private var pageCounter: some View {
        Group {
            HStack(spacing: 6) {
                Image(systemName: bookmarked ? "bookmark.fill" : "square.grid.2x2")
                    .font(.caption)
                Text(title)
            }
            .font(.headline)
            .fontWeight(.semibold)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(.capsule)
        }
        .gesture(LongPressGesture().exclusively(before: TapGesture()).onEnded { result in
            switch result {
            case .first: commands.jump()
            case .second: showPages()
            }
        })
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { showPages() }
        .accessibilityAction(named: L10n.Localizable.Books.jump, commands.jump)
        .glassEffect(.regular.interactive())
        .accessibilityLabel(L10n.Localizable.Books.overview)
        .accessibilityValue(title)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            ReaderTextMenu(mode: $textMode, target: $targetLanguage)

            if windowSize.width > windowSize.height && setting.readingDirection != .vertical {
                Menu {
                    Toggle(L10n.Localizable.ReadingView.ToolbarItem.Title.dualPageMode,
                           systemImage: "rectangle.split.2x1", isOn: $setting.enablesDualPageMode)
                    Toggle(L10n.Localizable.ReadingView.ToolbarItem.Title.exceptTheCover,
                           systemImage: "book.closed", isOn: $setting.exceptCover)
                        .disabled(!setting.enablesDualPageMode)
                } label: {
                    Image(systemSymbol: .rectangleSplit2x1)
                        .symbolVariant(setting.enablesDualPageMode ? .fill : .none)
                        .font(.title2)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.Localizable.ReadingView.ToolbarItem.Title.dualPageMode)
            }

            Menu {
                Picker(L10n.Localizable.ReadingView.ToolbarItem.Title.autoPlay, selection: $autoPlayPolicy) {
                    ForEach(AutoPlayPolicy.allCases) { policy in
                        Label(policy.value, systemImage: policy == .off ? "stop.circle" : "timer").tag(policy)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemSymbol: .timer)
                    .font(.title2)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.Localizable.ReadingView.ToolbarItem.Title.autoPlay)
            .accessibilityValue(autoPlayPolicy.value)

            ToolbarFeaturesMenu {
                Button(bookmarked ? L10n.Localizable.Books.removeBookmark : L10n.Localizable.Books.addBookmark,
                       systemImage: bookmarked ? "bookmark.slash" : "bookmark", action: commands.bookmark)
                ReaderDirectionPicker(direction: $setting.readingDirection)
                Button(L10n.Localizable.ReadingView.ToolbarItem.Button.readingSetting,
                       systemImage: "gear", action: navigateSettingAction)
                Divider()
                Button(L10n.Localizable.ReadingView.ToolbarItem.Button.retryAllFailedImages,
                       systemImage: "exclamationmark.arrow.triangle.2.circlepath", action: retryAllFailedImagesAction)
                Button(L10n.Localizable.ReadingView.ToolbarItem.Button.reloadAllImages,
                       systemImage: "arrow.counterclockwise", action: reloadAllImagesAction)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.title2)
            .frame(width: 40, height: 44)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, 4)
        .glassEffect(.regular.interactive())
    }
}

struct ReaderDirectionPicker: View {
    @Binding var direction: ReadingDirection

    var body: some View {
        Picker(selection: $direction) {
            Label(ReadingDirection.vertical.value, systemImage: "arrow.down").tag(ReadingDirection.vertical)
            Label(ReadingDirection.rightToLeft.value, systemImage: "arrow.left").tag(ReadingDirection.rightToLeft)
            Label(ReadingDirection.leftToRight.value, systemImage: "arrow.right").tag(ReadingDirection.leftToRight)
        } label: {
            Label(L10n.Localizable.ReadingSettingView.Title.direction, systemImage: "arrow.left.and.right")
        }
        .pickerStyle(.menu)
    }
}

struct ReaderTextPicker: View {
    private typealias Strings = L10n.Localizable.ReadingView.TextMode
    @Binding var mode: ReaderTextMode

    var body: some View {
        Picker(selection: $mode) {
            Label(Strings.off, systemImage: "circle.slash").tag(ReaderTextMode.off)
            Label(Strings.liveText, systemImage: "text.viewfinder").tag(ReaderTextMode.liveText)
                .disabled(!ImageAnalyzer.isSupported)
            Label(Strings.translate, systemImage: "translate").tag(ReaderTextMode.translation)
        } label: {
            Label(Strings.mode, systemImage: "text.viewfinder")
        }
    }
}

private struct ReaderTextMenu: View {
    private typealias Strings = L10n.Localizable.ReadingView.TextMode
    @Binding var mode: ReaderTextMode
    @Binding var target: String
    @Environment(\.readerCommands) private var commands
    @Environment(\.locale) private var locale

    private func name(_ id: String) -> String {
        locale.localizedString(forIdentifier: id) ?? id
    }

    var body: some View {
        Menu {
            ReaderTextPicker(mode: $mode).pickerStyle(.inline)
            if mode == .translation {
                Toggle(L10n.Localizable.Session.showOriginal, systemImage: "text.viewfinder",
                       isOn: commands.showOriginal)
            }
            Menu {
                ReaderLanguagePicker(target: $target).pickerStyle(.inline)
            } label: {
                Label(Strings.target, systemImage: "globe")
                Text(target.isEmpty ? Strings.appLanguage : name(target))
            }
        } label: {
            Image(systemName: mode == .translation ? "translate" : "viewfinder.circle")
                .symbolVariant(mode == .liveText ? .fill : .none)
                .font(.title2)
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Strings.mode)
        .accessibilityValue(
            mode == .translation ? Strings.translate : mode == .liveText ? Strings.liveText : Strings.off
        )
    }
}

struct ReaderLanguagePicker: View {
    private typealias Strings = L10n.Localizable.ReadingView.TextMode
    @Binding var target: String
    @State private var languages = [String]()
    @Environment(\.locale) private var locale

    private func name(_ id: String) -> String {
        locale.localizedString(forIdentifier: id) ?? id
    }

    var body: some View {
        Picker(selection: $target) {
            Text(Strings.appLanguage).tag("")
            if !target.isEmpty && !languages.contains(target) {
                Text(name(target)).tag(target)
            }
            ForEach(languages, id: \.self) { id in
                Text(name(id)).tag(id)
            }
        } label: {
            Label(Strings.target, systemImage: "globe")
        }
        .task {
            let availability: LanguageAvailability
            if #available(iOS 26.4, *) {
                availability = LanguageAvailability(preferredStrategy: .highFidelity)
            } else {
                availability = LanguageAvailability()
            }
            let supported = await availability.supportedLanguages
            languages = Set(supported.map { ReaderTranslationPage.languageID($0.minimalIdentifier) })
                .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        }
    }
}

// MARK: LowerPanel
private struct LowerPanel: View {
    @Environment(\.windowSize) private var windowSize
    @Binding private var showsSliderPreview: Bool
    @Binding private var sliderValue: Float
    private let previewURLs: [Int: URL]
    private let previewRevision: UUID?
    private let range: ClosedRange<Float>
    private let isReversed: Bool
    private let fetchPreviewURLsAction: (Int) -> Void

    init(
        showsSliderPreview: Binding<Bool>, sliderValue: Binding<Float>,
        previewURLs: [Int: URL], previewRevision: UUID?, range: ClosedRange<Float>, isReversed: Bool,
        fetchPreviewURLsAction: @escaping (Int) -> Void
    ) {
        _showsSliderPreview = showsSliderPreview
        _sliderValue = sliderValue
        self.previewURLs = previewURLs
        self.previewRevision = previewRevision
        self.range = range
        self.isReversed = isReversed
        self.fetchPreviewURLsAction = fetchPreviewURLsAction
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsSliderPreview {
                let index = min(Int(range.upperBound), max(1, Int(sliderValue.rounded())))
                PreviewGridCell(
                    index: index, originalURL: previewURLs[index], revision: previewRevision,
                    selectAction: {}, loadAction: {}
                )
                    .id(index)
                    .frame(width: min(148, max(78, shortSide * 0.26)))
                    .padding(.bottom, 8)
                    .padding(.top, 12)
                    .allowsHitTesting(false)
                    .task(id: index) {
                        guard previewURLs[index] == nil else { return }
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        fetchPreviewURLsAction(index)
                    }
            }

            HStack {
                Text(isReversed ? "\(Int(range.upperBound))" : "\(Int(range.lowerBound))")
                    .fontWeight(.medium)
                    .font(.caption)
                    .padding()

                Slider(
                    value: $sliderValue,
                    in: range,
                    step: 1,
                    onEditingChanged: { showsSliderPreview = $0 }
                )
                .frame(maxWidth: min(shortSide * 0.6, 900))
                .rotationEffect(.init(degrees: isReversed ? 180 : 0))

                Text(isReversed ? "\(Int(range.lowerBound))" : "\(Int(range.upperBound))")
                    .fontWeight(.medium)
                    .font(.caption)
                    .padding()
            }
        }
        .background(Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {}
        .glassEffect(in: .rect(cornerRadius: 16))
        .padding(.horizontal, 8)
    }

    private var shortSide: CGFloat {
        min(windowSize.width, windowSize.height)
    }
}
