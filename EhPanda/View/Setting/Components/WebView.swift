//
//  WebView.swift
//  EhPanda
//

import WebKit
import SwiftUI

struct WebView: UIViewControllerRepresentable {
    private let url: URL
    private let loginDoneAction: (() -> Void)?

    init(url: URL, loginDoneAction: (() -> Void)? = nil) {
        self.url = url
        self.loginDoneAction = loginDoneAction
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var parent: WebView
        private var didCompleteLogin = false
        private var loginCompletionPolicy = WebLoginCompletionPolicy()

        init(parent: WebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard parent.loginDoneAction != nil, !didCompleteLogin else { return }

            let navigationURL = webView.url
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                cookies.forEach { HTTPCookieStorage.shared.setCookie($0) }

                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          !didCompleteLogin,
                          loginCompletionPolicy.shouldComplete(
                            navigationURL: navigationURL,
                            hasCredentials: CookieUtil.didLogin
                          )
                    else { return }
                    didCompleteLogin = true
                    parent.loginDoneAction?()
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Logger.error(error)
        }
    }

    func makeCoordinator() -> WebView.Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> EmbeddedWebviewController {
        let managingTags = url == Defaults.URL.myTags
        let webViewController = EmbeddedWebviewController(coordinator: context.coordinator, isolated: managingTags)
        webViewController.loadUrl(url, usesSiteSession: managingTags)

        return webViewController
    }

    func updateUIViewController(
        _ uiViewController: EmbeddedWebviewController,
        context: UIViewControllerRepresentableContext<WebView>
    ) {}
}

struct WebLoginCompletionPolicy {
    private(set) var hasPresentedLoginPage = false

    mutating func shouldComplete(
        navigationURL: URL?,
        hasCredentials: Bool
    ) -> Bool {
        let isLoginPage = Self.isLoginPage(navigationURL)
        if isLoginPage {
            hasPresentedLoginPage = true
        }
        return hasPresentedLoginPage && !isLoginPage && hasCredentials
    }

    private static func isLoginPage(_ url: URL?) -> Bool {
        guard let url,
              let components = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
              )
        else { return false }

        return components.queryItems?.contains {
            $0.name.caseInsensitiveCompare("act") == .orderedSame
                && $0.value?.caseInsensitiveCompare("login") == .orderedSame
        } == true
    }
}

final class EmbeddedWebviewController: UIViewController {
    private var webview: WKWebView

    init(coordinator: WebView.Coordinator, isolated: Bool) {
        let configuration = WKWebViewConfiguration()
        if isolated { configuration.websiteDataStore = .nonPersistent() }
        webview = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webview.navigationDelegate = coordinator
        webview.uiDelegate = coordinator
    }

    required init?(coder: NSCoder) {
        webview = WKWebView()
        super.init(coder: coder)
    }

    func loadUrl(_ url: URL, usesSiteSession: Bool) {
        let request = URLRequest(url: url)
        guard usesSiteSession else {
            webview.load(request)
            return
        }
        // A manually entered account may differ from the last WebKit login.
        let names = [Defaults.Cookie.ipbMemberId, Defaults.Cookie.ipbPassHash, Defaults.Cookie.igneous]
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        let store = webview.configuration.websiteDataStore.httpCookieStore
        Task { @MainActor [weak self] in
            for cookie in cookies where names.contains(cookie.name) {
                await store.setCookie(cookie)
            }
            self?.webview.load(request)
        }
    }

    override func loadView() {
        view = webview
    }
}
