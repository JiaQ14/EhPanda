//
//  AboutView.swift
//  EhPanda
//

import SwiftUI

struct AboutView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent(L10n.Localizable.AboutView.Title.version, value: "\(AppUtil.version) (\(AppUtil.build))")
                if let url = URL(string: L10n.Constant.App.Contact.Link.gitHub) {
                    Link(destination: url) {
                        LabeledContent {
                            Text(url.pathComponents.dropFirst().joined(separator: "/"))
                        } label: {
                            Label("GitHub", systemImage: "arrow.up.right.square")
                        }
                    }
                }
                NavigationLink {
                    LegacyCreditsView()
                } label: {
                    Label(L10n.Localizable.AboutView.Title.legacyCredits, systemImage: "person.2")
                }
            }
            Section(L10n.Localizable.AboutView.Section.Title.acknowledgements) {
                ForEach(Self.libraries) { $0 }
            }
        }
        .appNavigationTitle(L10n.Localizable.AboutView.Title.ehPanda)
    }

    static let libraries = [
        Credit("AlertKit", "EhPanda-Team/AlertKit"),
        Credit("Combine Schedulers", "pointfreeco/combine-schedulers"),
        Credit("DeprecatedAPI", "EhPanda-Team/DeprecatedAPI"),
        Credit("EhTagTranslation/Database", TranslatableLanguage.simplifiedChinese.repoName),
        Credit("EhTagTranslation (EN)", TranslatableLanguage.english.repoName),
        Credit("EhTagTranslation (JA)", TranslatableLanguage.japanese.repoName),
        Credit("FilePicker", "markrenaud/FilePicker"),
        Credit("Kanna", "tid-kijyun/Kanna"),
        Credit("Kingfisher", "onevcat/Kingfisher"),
        Credit("SFSafeSymbols", "SFSafeSymbols/SFSafeSymbols"),
        Credit("Swift Case Paths", "pointfreeco/swift-case-paths"),
        Credit("Swift Clocks", "pointfreeco/swift-clocks"),
        Credit("Swift Collections", "apple/swift-collections"),
        Credit("Swift Concurrency Extras", "pointfreeco/swift-concurrency-extras"),
        Credit("Swift Custom Dump", "pointfreeco/swift-custom-dump"),
        Credit("Swift Dependencies", "pointfreeco/swift-dependencies"),
        Credit("Swift Identified Collections", "pointfreeco/swift-identified-collections"),
        Credit("Swift Navigation", "pointfreeco/swift-navigation"),
        Credit("Swift Perception", "pointfreeco/swift-perception"),
        Credit("Swift Sharing", "pointfreeco/swift-sharing"),
        Credit("Swift Syntax", "swiftlang/swift-syntax"),
        Credit("SwiftCommonMark", "gonzalezreal/SwiftCommonMark"),
        Credit("SwiftGen", "SwiftGen/SwiftGen"),
        Credit("SwiftLint", "realm/SwiftLint"),
        Credit("SwiftyBeaver", "SwiftyBeaver/SwiftyBeaver"),
        Credit("SwiftyOpenCC", "ddddxxx/SwiftyOpenCC"),
        Credit("The Composable Architecture", "pointfreeco/swift-composable-architecture"),
        Credit("TTProgressHUD", "EhPanda-Team/TTProgressHUD"),
        Credit("UIImageColors", "jathu/UIImageColors"),
        Credit("XCTest Dynamic Overlay", "pointfreeco/xctest-dynamic-overlay")
    ]
}

struct LegacyCreditsView: View {
    var body: some View {
        Form {
            Section {
                Credit("taylorlannister", "taylorlannister")
                Credit("Luminescent_yq")
                Credit("caxerx", "caxerx")
                Credit("honjow", "honjow")
            } header: {
                Text(L10n.Localizable.AboutView.Section.Title.specialThanks)
            } footer: {
                Text(L10n.Constant.App.copyright)
            }
            Section(L10n.Localizable.AboutView.Section.Title.codeLevelContributors) {
                Credit("Chihchy", "chihchy")
                Credit("Zack Asahina", "aalberrty")
                Credit("Jimmy Prime", "Jimmy-Prime")
                Credit("xioxin", "xioxin")
                Credit("vvbbnn00", "vvbbnn00")
            }
            Section(L10n.Localizable.AboutView.Section.Title.translationContributors) {
                Credit("雲豹 ΦωΦ", "Nebulosa-Cat")
                Credit("PaulHaeussler", "PaulHaeussler")
                Credit("caxerx", "caxerx")
                Credit("ɴᴇᴋᴏ", "NeKoOuO")
            }
        }
        .appNavigationTitle(L10n.Localizable.AboutView.Title.legacyCredits)
    }
}

struct Credit: View, Identifiable {
    let name: String
    let url: URL?
    var id: String { name }

    init(_ name: String, _ githubPath: String? = nil) {
        self.name = name
        self.url = githubPath.flatMap { URL(string: "https://github.com/\($0)") }
    }

    var body: some View {
        if let url {
            Link(destination: url) {
                HStack {
                    Text(verbatim: name).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "arrow.up.right").imageScale(.small).foregroundStyle(.secondary)
                }
            }
        } else {
            Text(verbatim: name)
        }
    }
}

#Preview {
    NavigationStack { AboutView() }
}
