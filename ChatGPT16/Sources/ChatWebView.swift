import SwiftUI
import WebKit

final class ChatWebViewModel: ObservableObject {
    static let homeURL = URL(string: "https://chatgpt.com/")!
    static let repoURL = URL(string: "sileo://source/https://duynamlaocai.github.io/DNRepo/")!
    static let modernUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var estimatedProgress: Double = 0
    @Published var errorMessage: String?
    @Published var popupWebView: WKWebView?

    weak var webView: WKWebView?

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func reload() {
        errorMessage = nil
        if webView?.url == nil {
            webView?.load(URLRequest(url: Self.homeURL))
        } else {
            webView?.reload()
        }
    }

    func goHome() {
        errorMessage = nil
        webView?.load(URLRequest(url: Self.homeURL))
    }

    func clearCacheAndReload() {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            store.removeData(ofTypes: types, for: records) {
                DispatchQueue.main.async {
                    self.goHome()
                }
            }
        }
    }

    func openSileoRepo() {
        if UIApplication.shared.canOpenURL(Self.repoURL) {
            UIApplication.shared.open(Self.repoURL)
        } else if let fallback = URL(string: "https://duynamlaocai.github.io/DNRepo/") {
            UIApplication.shared.open(fallback)
        }
    }
}

struct ChatWebView: UIViewRepresentable {
    @ObservedObject var viewModel: ChatWebViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = ChatWebViewModel.modernUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0x21 / 255.0, green: 0x21 / 255.0, blue: 0x21 / 255.0, alpha: 1)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic

        let refreshControl = UIRefreshControl()
        refreshControl.tintColor = .white
        refreshControl.addTarget(context.coordinator, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl

        context.coordinator.observe(webView)
        viewModel.webView = webView
        webView.load(URLRequest(url: ChatWebViewModel.homeURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let viewModel: ChatWebViewModel
        private var observations: [NSKeyValueObservation] = []

        init(viewModel: ChatWebViewModel) {
            self.viewModel = viewModel
        }

        func observe(_ webView: WKWebView) {
            observations = [
                webView.observe(\.canGoBack, options: .new) { [weak self] wv, _ in
                    DispatchQueue.main.async { self?.viewModel.canGoBack = wv.canGoBack }
                },
                webView.observe(\.canGoForward, options: .new) { [weak self] wv, _ in
                    DispatchQueue.main.async { self?.viewModel.canGoForward = wv.canGoForward }
                },
                webView.observe(\.isLoading, options: .new) { [weak self] wv, _ in
                    DispatchQueue.main.async {
                        self?.viewModel.isLoading = wv.isLoading
                        if !wv.isLoading {
                            wv.scrollView.refreshControl?.endRefreshing()
                        }
                    }
                },
                webView.observe(\.estimatedProgress, options: .new) { [weak self] wv, _ in
                    DispatchQueue.main.async { self?.viewModel.estimatedProgress = wv.estimatedProgress }
                }
            ]
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            viewModel.reload()
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.viewModel.errorMessage = nil
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.viewModel.errorMessage = error.localizedDescription
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.viewModel.errorMessage = error.localizedDescription
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil || !(navigationAction.targetFrame?.isMainFrame ?? true) {
                if let url = navigationAction.request.url {
                    let host = url.host?.lowercased() ?? ""
                    let isAuthPopup = host.contains("openai.com")
                        || host.contains("chatgpt.com")
                        || host.contains("google.com")
                        || host.contains("apple.com")
                        || host.contains("microsoftonline.com")
                        || host.contains("live.com")
                        || host.contains("auth0.com")
                    if isAuthPopup {
                        let popup = WKWebView(frame: .zero, configuration: configuration)
                        popup.customUserAgent = ChatWebViewModel.modernUserAgent
                        popup.navigationDelegate = self
                        popup.uiDelegate = self
                        DispatchQueue.main.async {
                            self.viewModel.popupWebView = popup
                        }
                        return popup
                    } else {
                        webView.load(navigationAction.request)
                    }
                }
            }
            return nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            DispatchQueue.main.async {
                if self.viewModel.popupWebView === webView {
                    self.viewModel.popupWebView = nil
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            if origin.host.hasSuffix("chatgpt.com") || origin.host.hasSuffix("openai.com") {
                decisionHandler(.grant)
            } else {
                decisionHandler(.prompt)
            }
        }
    }
}

struct PopupWebViewSheet: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
