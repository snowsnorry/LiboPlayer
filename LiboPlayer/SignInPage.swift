import SwiftUI
import WebKit

struct SignInPage: View {
    let didSignIn: (String) -> Void

    @Environment(PodcastLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var attempt = 0
    @State private var showingTelegram = false
    @State private var saving = false
    @State private var openingIdentity: UUID?
    @State private var cancelled = false
    @State private var pendingCredential: StudioCredential?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                padDialog
            } else {
                AccountPanel(expanded: showingTelegram && errorMessage == nil, closeDisabled: saving, close: close) {
                    if let errorMessage {
                        ScrollView {
                            retryPrompt(errorMessage)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    } else {
                        explanation
                        loginView
                    }
                }
            }
        }
        .onAppear { openingIdentity = library.identityGeneration }
        .onDisappear { cancelled = true }
        .interactiveDismissDisabled(saving)
    }

    private var padDialog: some View {
        let expanded = showingTelegram && errorMessage == nil
        return GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .onTapGesture { if !saving { close() } }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    AccountPanelHeader(title: expanded ? "Telegram" : "Sign in to Libo/Libo",
                                       closeDisabled: saving, close: close)
                    if let errorMessage {
                        retryPrompt(errorMessage)
                    } else {
                        explanation
                        loginView
                            .frame(minHeight: expanded ? 0 : 54, maxHeight: expanded ? .infinity : 54)
                            .padding(.top, expanded ? 0 : 4)
                    }
                }
                .padding(24)
                .frame(width: min(expanded ? 500 : 400, max(1, geometry.size.width - 32)),
                       height: expanded ? min(580, max(1, geometry.size.height - 32)) : nil)
                .fixedSize(horizontal: false, vertical: !expanded)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
                .shadow(color: .black.opacity(0.15), radius: 20, y: 6)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: expanded)
                .accessibilityAction(.escape) { if !saving { close() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .presentationBackground(.clear)
    }

    private func retryPrompt(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).foregroundStyle(.secondary)
            Button("Try Again", action: retry)
            Button("Cancel", role: .cancel, action: close)
        }
        .buttonStyle(AccountDialogButtonStyle())
    }

    @ViewBuilder private var explanation: some View {
        if !showingTelegram {
            Text("Connect your Telegram account to Libo/Libo.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var loginView: some View {
        LoginView(popupChanged: { showingTelegram = $0 }) { result in
            guard !cancelled, !saving, errorMessage == nil else { return }
            switch result {
            case .success(let credential): finish(using: credential)
            case .failure(let error): errorMessage = LibraryError.message(for: error)
            }
        }
        .id(attempt)
        .disabled(saving)
        .overlay { if saving { ProgressView() } }
    }

    private func close() {
        cancelled = true
        dismiss()
    }

    private func retry() {
        errorMessage = nil
        if let pendingCredential {
            finish(using: pendingCredential)
        } else {
            showingTelegram = false
            attempt += 1
        }
    }

    private func finish(using credential: StudioCredential) {
        guard !saving, !cancelled, library.identityGeneration == openingIdentity else { dismiss(); return }
        saving = true
        pendingCredential = credential
        Task {
            defer { saving = false }
            do {
                let sessionID = try await library.useCredential(credential)
                didSignIn(sessionID)
                dismiss()
            } catch {
                if error as? LibraryError == .expired { pendingCredential = nil }
                errorMessage = LibraryError.message(for: error)
            }
        }
    }


}

private struct LoginView: UIViewControllerRepresentable {
    let popupChanged: (Bool) -> Void
    let onResult: (Result<StudioCredential, Error>) -> Void

    func makeUIViewController(context: Context) -> LoginController {
        let controller = LoginController()
        controller.popupChanged = popupChanged
        controller.onResult = onResult
        return controller
    }
    func updateUIViewController(_ controller: LoginController, context: Context) {}
    static func dismantleUIViewController(_ controller: LoginController, coordinator: ()) {
        controller.stop()
    }
}

@MainActor
private final class LoginController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    fileprivate var popupChanged: ((Bool) -> Void)?
    fileprivate var onResult: ((Result<StudioCredential, Error>) -> Void)?
    private var windows: [WKWebView] = []
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(self, name: "studioLogin")
        let main = attach(configuration: configuration)
        main.isHidden = true
        main.isOpaque = false
        main.backgroundColor = .clear
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        view.addSubview(spinner)
        spinner.startAnimating()
        var request = URLRequest(url: StudioSite.home.appending(queryItems: [URLQueryItem(name: "start", value: "profile")]))
        request.timeoutInterval = 30
        main.load(request)
    }

    func stop() {
        onResult = nil
        popupChanged = nil
        windows.first?.configuration.userContentController.removeScriptMessageHandler(forName: "studioLogin")
        for web in windows {
            web.navigationDelegate = nil
            web.uiDelegate = nil
            web.stopLoading()
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === windows.first else { return }
        webView.isHidden = true
        spinner.startAnimating()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === windows.first, StudioSite.isPlayer(webView.url) else { return }
        webView.callAsyncJavaScript(Self.prepareWidget, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self, self.onResult != nil else { return }
            self.spinner.stopAnimating()
            switch result {
            case .success:
                webView.isHidden = webView !== self.windows.last
            case .failure(let error): self.onResult?(.failure(error))
            }
        }
    }

    // Use the studio's own widget and exchange. An existing guest or member token in
    // localStorage is not evidence that a new sign-in succeeded.
    private static let prepareWidget = """
        if (location.origin !== 'https://play.libolibo.me') throw Error('Unexpected origin');

        const bridge = window.webkit.messageHandlers.studioLogin;
        const isExchange = config => config?.method?.toLowerCase() === 'post'
            && new URL(config.url, location.href).href === location.origin + '/webAuth';
        axios.interceptors.response.use(response => {
            if (isExchange(response.config)) bridge.postMessage(response.data?.token || '');
            return response;
        }, error => {
            if (isExchange(error.config)) bridge.postMessage('');
            return Promise.reject(error);
        });

        const findWidget = () => document.querySelector('iframe[id^="telegram-login-"][src^="https://oauth.telegram.org/embed/"]');
        const box = document.createElement('div');
        box.id = 'libo-player-login';
        document.body.append(box);
        const style = document.createElement('style');
        style.textContent = `
            html, body { background: transparent !important; overflow: hidden !important; }
            body > :not(#libo-player-login) { display: none !important; }
            #libo-player-login iframe { border-radius: 10px; }
            #libo-player-login { position: fixed; inset: 0; display: grid; place-items: center; }
        `;
        document.head.append(style);
        const existing = findWidget();
        if (existing) {
            // Moving the original element retains the studio widget's authentication handlers.
            if (box.moveBefore) box.moveBefore(existing, null);
            else box.append(existing);
        } else {
            window.renderTelegramWidget(box.id, 'onTgWebAuth');
        }
        await new Promise((resolve, reject) => {
            const deadline = performance.now() + 15000;
            function check() {
                const frame = box.querySelector('iframe');
                // The Telegram script sets this flag on a ready message from this specific frame.
                if (frame?._ready) resolve();
                else if (performance.now() >= deadline) reject(Error('Widget unavailable'));
                else setTimeout(check, 100);
            }
            check();
        });
        return null;
        """

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard message.webView === windows.first, message.frameInfo.isMainFrame,
              origin.protocol == "https", origin.host == StudioSite.home.host, [0, 443].contains(origin.port),
              StudioSite.isPlayer(message.webView?.url), let token = message.body as? String else { return }
        if token.isEmpty { onResult?(.failure(LibraryError.unavailable)) }
        else { onResult?(.success(StudioCredential(token: token, signedIn: true))) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { onResult?(.failure(error)) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { onResult?(.failure(error)) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onResult?(.failure(LibraryError.unavailable))
    }

    private func attach(configuration: WKWebViewConfiguration) -> WKWebView {
        let web = WKWebView(frame: view.bounds, configuration: configuration)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.uiDelegate = self
        web.navigationDelegate = self
        windows.append(web)
        view.addSubview(web)
        return web
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // WebKit supplies the configuration that connects the Telegram popup to its opener.
        windows.last?.isHidden = true
        let popup = attach(configuration: configuration)
        popupChanged?(true)
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard windows.first !== webView else { return }
        windows.removeAll { $0 === webView }
        webView.removeFromSuperview()
        windows.last?.isHidden = false
        popupChanged?(windows.count > 1)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if url.scheme == "tg" || (url.scheme == "https" && url.host == "t.me" && action.navigationType == .linkActivated) {
            decisionHandler(.cancel)
            UIApplication.shared.open(url)
            return
        }
        if action.targetFrame?.isMainFrame == true {
            let allowed = StudioSite.isPlayer(url) || (url.scheme == "https" && url.host == "oauth.telegram.org")
                || url.absoluteString == "about:blank"
            decisionHandler(allowed ? .allow : .cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}
