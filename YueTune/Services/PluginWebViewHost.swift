import Foundation
import WebKit
import UIKit

/// Hosts the two web-backed plugin APIs:
/// - `coda.ui.openPage` (a per-plugin web page whose requests to allowlisted
///   hosts are bridged through the host session with the page's cookie jar);
/// - `coda.ui.openWebSession` (a visible sign-in web view that resolves once
///   the requested cookie appears).
final class PluginWebViewHost {
    static let shared = PluginWebViewHost()

    private var pages: [String: PluginWebPage] = [:]
    private var sessions: [String: PluginWebSession] = [:]
    private let lock = NSLock()

    private init() {}

    func openPage(
        pluginID: String,
        urlString: String,
        fetchHosts: [String],
        pluginDirectory: URL,
        completion: @escaping (Result<String, PluginHostError>) -> Void
    ) {
        DispatchQueue.main.async {
            let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                completion(.failure(PluginHostError(code: "invalid-argument", message: "无效的页面地址：\(trimmed)")))
                return
            }
            let pageID = "page-" + UUID().uuidString.lowercased()
            let page = PluginWebPage(
                id: pageID,
                url: url,
                fetchHosts: Set(fetchHosts.map { $0.lowercased() }),
                directory: pluginDirectory
            )
            self.lock.lock()
            self.pages[pageID] = page
            self.lock.unlock()
            page.load { result in
                switch result {
                case .success:
                    completion(.success(pageID))
                case .failure(let error):
                    self.lock.lock()
                    self.pages.removeValue(forKey: pageID)
                    self.lock.unlock()
                    page.close {}
                    completion(.failure(error))
                }
            }
        }
    }

    func page(id: String) -> PluginWebPage? {
        lock.lock()
        defer { lock.unlock() }
        return pages[id]
    }

    func removePage(id: String) {
        lock.lock()
        pages.removeValue(forKey: id)
        lock.unlock()
    }

    func runPage(
        id: String,
        _ work: @escaping (PluginWebPage) -> Void,
        completion: @escaping (Result<String, PluginHostError>) -> Void
    ) {
        DispatchQueue.main.async {
            guard let page = self.page(id: id) else {
                completion(.failure(PluginHostError(code: "not-found", message: "页面已关闭")))
                return
            }
            work(page)
        }
    }

    // MARK: - Web sign-in session

    func openWebSession(
        options: [String: Any],
        completion: @escaping (Result<String, PluginHostError>) -> Void
    ) {
        DispatchQueue.main.async {
            let urlString = (options["url"] as? String) ?? ""
            guard let url = URL(string: urlString),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                completion(.failure(PluginHostError(code: "invalid-argument", message: "无效的登录地址")))
                return
            }
            let sessionID = "session-" + UUID().uuidString.lowercased()
            let session = PluginWebSession(
                url: url,
                title: (options["title"] as? String) ?? "登录",
                userAgent: options["userAgent"] as? String,
                finishCookie: (options["finish"] as? [String: Any])?["cookie"] as? String
            )
            self.lock.lock()
            self.sessions[sessionID] = session
            self.lock.unlock()
            session.completion = { [weak self] result in
                self?.lock.lock()
                self?.sessions.removeValue(forKey: sessionID)
                self?.lock.unlock()
                completion(result)
            }
            session.present()
        }
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

// MARK: - Plugin web page

final class PluginWebPage: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let id: String
    let url: URL
    let fetchHosts: Set<String>
    let directory: URL

    private var webView: WKWebView!
    private var offscreenContainer: UIView?
    private var presentedController: UIViewController?
    private var loadCompletions: [(Result<Void, PluginHostError>) -> Void] = []
    private var isLoaded = false
    private var isClosed = false

    init(id: String, url: URL, fetchHosts: Set<String>, directory: URL) {
        self.id = id
        self.url = url
        self.fetchHosts = fetchHosts
        self.directory = directory
        super.init()
        configureWebView()
    }

    private func configureWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        let controller = WKUserContentController()
        controller.add(self as WKScriptMessageHandler, name: "ytPageFetch")
        controller.addUserScript(WKUserScript(
            source: PluginWebPage.bridgeInjectionScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        configuration.userContentController = controller
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        webView = view
        attachOffscreen()
    }

    private func attachOffscreen() {
        guard let rootView = PluginWebViewHost.topViewController()?.view else { return }
        if webView.superview !== rootView {
            webView.removeFromSuperview()
            webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            webView.alpha = 0.01
            rootView.addSubview(webView)
        }
    }

    // MARK: Navigation

    func load(completion: @escaping (Result<Void, PluginHostError>) -> Void) {
        if isClosed {
            completion(.failure(PluginHostError(code: "cancelled", message: "页面已关闭")))
            return
        }
        loadCompletions.append(completion)
        isLoaded = false
        webView.load(URLRequest(url: url))
    }

    func load() {
        isLoaded = false
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        let pending = loadCompletions
        loadCompletions.removeAll()
        pending.forEach { $0(.success(())) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failLoad(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failLoad(error)
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.performDefaultHandling, nil)
    }

    private func failLoad(_ error: Error) {
        let pending = loadCompletions
        loadCompletions.removeAll()
        let hostError = PluginWebPage.mapWebError(error)
        pending.forEach { $0(.failure(hostError)) }
    }

    // MARK: Evaluations

    func evaluate(script: String, argument: Any?, completion: @escaping (Result<String, PluginHostError>) -> Void) {
        if isClosed {
            completion(.failure(PluginHostError(code: "cancelled", message: "页面已关闭")))
            return
        }
        let start = {
            var args: [String: Any] = [:]
            if let dict = argument as? [String: Any] {
                args = dict
            } else if let value = argument, !(value is NSNull) {
                args = ["value": value]
            }
            self.webView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { result in
                switch result {
                case .success(let value):
                    let encoded = value == nil ? "null" : PluginJSON.encode(value as Any)
                    completion(.success(encoded))
                case .failure(let error):
                    completion(.failure(PluginWebPage.mapWebError(error)))
                }
            }
        }
        if isLoaded {
            start()
        } else {
            load { result in
                switch result {
                case .success:
                    start()
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    func runScript(relativePath: String, completion: @escaping (Result<String, PluginHostError>) -> Void) {
        let cleaned = relativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !cleaned.isEmpty,
              !cleaned.hasPrefix("/"),
              !cleaned.split(separator: "/").contains("..") else {
            completion(.failure(PluginHostError(code: "invalid-argument", message: "脚本路径无效")))
            return
        }
        let base = directory.standardizedFileURL
        let candidate = base.appendingPathComponent(cleaned).standardizedFileURL
        guard candidate.path.hasPrefix(base.path + "/"),
              let code = try? String(contentsOf: candidate, encoding: .utf8) else {
            completion(.failure(PluginHostError(code: "not-found", message: "找不到脚本：\(cleaned)")))
            return
        }
        webView.evaluateJavaScript(code) { value, error in
            if let error {
                completion(.failure(PluginWebPage.mapWebError(error)))
                return
            }
            let encoded = value == nil ? "null" : PluginJSON.encode(value as Any)
            completion(.success(encoded))
        }
    }

    func cookies(completion: @escaping (Result<String, PluginHostError>) -> Void) {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let list: [[String: Any]] = cookies.map { cookie in
                [
                    "name": cookie.name,
                    "value": cookie.value,
                    "domain": cookie.domain,
                    "path": cookie.path
                ]
            }
            completion(.success(PluginJSON.encode(list)))
        }
    }

    // MARK: Show / hide / close

    func show(title: String, completion: @escaping (Result<String, PluginHostError>) -> Void) {
        guard let presenter = PluginWebViewHost.topViewController() else {
            completion(.failure(PluginHostError(code: "network", message: "无法显示页面")))
            return
        }
        let controller = UIViewController()
        controller.title = title
        controller.view.backgroundColor = .systemBackground
        controller.navigationItem.title = title
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "关闭",
            style: .done,
            target: self,
            action: #selector(handleCloseButton)
        )
        webView.removeFromSuperview()
        webView.alpha = 1
        webView.frame = controller.view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(webView)
        let navigation = UINavigationController(rootViewController: controller)
        presentedController = navigation
        presenter.present(navigation, animated: true) {
            completion(.success("null"))
        }
    }

    func hide(completion: @escaping (Result<String, PluginHostError>) -> Void) {
        dismissPresented {
            completion(.success("null"))
        }
    }

    @objc private func handleCloseButton() {
        dismissPresented {}
    }

    private func dismissPresented(completion: @escaping () -> Void) {
        guard let presented = presentedController else {
            completion()
            return
        }
        presentedController = nil
        presented.dismiss(animated: true) {
            self.webView.removeFromSuperview()
            self.attachOffscreen()
            completion()
        }
    }

    func close(completion: @escaping (Result<String, PluginHostError>) -> Void) {
        isClosed = true
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "ytPageFetch")
        webView.stopLoading()
        dismissPresented { [weak self] in
            self?.webView.removeFromSuperview()
            self?.webView = nil
            completion(.success("null"))
        }
    }

    // MARK: Script message bridge

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "ytPageFetch",
              let body = message.body as? [String: Any],
              let bridgeID = PluginJSON.int(body["__ytBridgeId"]) else { return }
        let urlString = (body["url"] as? String) ?? ""
        let method = ((body["method"] as? String) ?? "GET").uppercased()
        let headers = (body["headers"] as? [String: Any]) ?? [:]
        let bodyText = body["body"] as? String
        let userAgent = body["userAgent"] as? String
        guard let target = URL(string: urlString),
              let scheme = target.scheme?.lowercased(),
              scheme == "https",
              let host = target.host?.lowercased(),
              fetchHosts.contains(host) else {
            resolveBridge(id: bridgeID, payload: ["status": 0, "headers": [String: String](), "body": "", "url": urlString])
            return
        }
        var request = URLRequest(url: target)
        request.httpMethod = method
        request.timeoutInterval = 30
        for (key, value) in headers {
            request.setValue("\(value)", forHTTPHeaderField: key)
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(userAgent ?? webView.customUserAgent ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        }
        if let bodyText {
            request.httpBody = bodyText.data(using: .utf8)
        }
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            let matched = cookies.filter { cookie in
                let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                return host == domain || host.hasSuffix("." + domain)
            }
            if !matched.isEmpty, request.value(forHTTPHeaderField: "Cookie") == nil {
                let header = matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                request.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                let http = response as? HTTPURLResponse
                var responseHeaders: [String: String] = [:]
                if let http {
                    for (rawKey, rawValue) in http.allHeaderFields {
                        responseHeaders[String(describing: rawKey).lowercased()] = String(describing: rawValue)
                    }
                }
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let payload: [String: Any] = [
                    "status": http?.statusCode ?? 0,
                    "headers": responseHeaders,
                    "body": text,
                    "url": http?.url?.absoluteString ?? urlString
                ]
                if let http, let data {
                    let setCookieLines = PluginHTTPResponseBuilder.splitSetCookieHeader(
                        (http.allHeaderFields.first { String(describing: $0.key).lowercased() == "set-cookie" }.map { String(describing: $0.value) }) ?? ""
                    )
                    _ = data
                    DispatchQueue.main.async { [weak self] in
                        guard let self, let webView = self.webView else { return }
                        let store = webView.configuration.websiteDataStore.httpCookieStore
                        for line in setCookieLines {
                            let parsed = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": line], for: target)
                            parsed.forEach { store.setCookie($0, completionHandler: nil) }
                        }
                        self.resolveBridge(id: bridgeID, payload: payload)
                    }
                } else if error != nil {
                    self.resolveBridge(id: bridgeID, payload: ["status": 0, "headers": [String: String](), "body": "", "url": urlString])
                } else {
                    self.resolveBridge(id: bridgeID, payload: payload)
                }
            }
            task.resume()
        }
    }

    private func resolveBridge(id: Int, payload: [String: Any]) {
        let encoded = PluginJSON.encode(payload)
        DispatchQueue.main.async { [weak self] in
            guard let self, let webView = self.webView else { return }
            webView.evaluateJavaScript("window.__ytBridgeResolve && window.__ytBridgeResolve(\(id), \(encoded));", completionHandler: nil)
        }
    }

    static func mapWebError(_ error: Error) -> PluginHostError {
        let nsError = error as NSError
        if nsError.domain == WKErrorDomain && nsError.code == 2 {
            return PluginHostError(code: "page-lost", message: "页面进程已结束")
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
            return PluginHostError(code: "cancelled", message: "已取消")
        }
        if nsError.domain == WKErrorDomain && nsError.code == 102 {
            return PluginHostError(code: "cancelled", message: "页面加载被中断")
        }
        return PluginHostError(code: "script-error", message: nsError.localizedDescription)
    }

    /// Injected at document start: routes `window.webkit.messageHandlers.codaFetch.postMessage`
    /// through a Promise-based bridge backed by the registered `ytPageFetch` handler.
    static let bridgeInjectionScript = #"""
    (function () {
      'use strict';
      var nativeHandler = null;
      try { nativeHandler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ytPageFetch; } catch (_) {}
      var seq = 0;
      var pending = {};
      window.__ytBridgeResolve = function (id, response) {
        var resolve = pending[id];
        if (!resolve) return;
        delete pending[id];
        resolve(response);
      };
      var bridgePost = function (msg) {
        return new Promise(function (resolve, reject) {
          if (!nativeHandler) { reject(new Error('bridge unavailable')); return; }
          var id = ++seq;
          pending[id] = resolve;
          try {
            nativeHandler.postMessage(Object.assign({}, msg || {}, { __ytBridgeId: id }));
          } catch (e) {
            delete pending[id];
            reject(e);
          }
        });
      };
      var codaHandler = { postMessage: function (msg) { return bridgePost(msg); } };
      var installed = false;
      try {
        var handlers = window.webkit && window.webkit.messageHandlers;
        if (handlers) {
          Object.defineProperty(handlers, 'codaFetch', { value: codaHandler, configurable: true });
          installed = (handlers.codaFetch === codaHandler);
        }
      } catch (_) { installed = false; }
      if (!installed) {
        try {
          Object.defineProperty(window, 'webkit', {
            value: { messageHandlers: { codaFetch: codaHandler } },
            configurable: true
          });
        } catch (_) {}
      }
    })();
    """#
}

// MARK: - Visible web sign-in session

final class PluginWebSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    let url: URL
    let title: String
    let userAgent: String?
    let finishCookieName: String?
    var completion: ((Result<String, PluginHostError>) -> Void)?

    private var webView: WKWebView!
    private var navigation: UINavigationController?
    private var pollTimer: Timer?
    private var finished = false

    init(url: URL, title: String, userAgent: String?, finishCookie: String?) {
        self.url = url
        self.title = title
        self.userAgent = userAgent
        self.finishCookieName = finishCookie
        super.init()
    }

    func present() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if let userAgent, !userAgent.isEmpty {
            webView.customUserAgent = userAgent
        }
        let controller = UIViewController()
        controller.title = title
        controller.view.backgroundColor = .systemBackground
        controller.navigationItem.title = title
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(handleCancel)
        )
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "完成",
            style: .done,
            target: self,
            action: #selector(handleDone)
        )
        webView.frame = controller.view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(webView)
        let nav = UINavigationController(rootViewController: controller)
        navigation = nav
        guard let presenter = PluginWebViewHost.topViewController() else {
            navigation = nil
            finish(.failure(PluginHostError(code: "network", message: "无法显示登录页面")))
            return
        }
        presenter.present(nav, animated: true) {
            self.webView.load(URLRequest(url: self.url))
            self.startPolling()
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            self?.checkCookies()
        }
    }

    private func checkCookies() {
        guard !finished else { return }
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, !self.finished else { return }
            if let name = self.finishCookieName, !name.isEmpty,
               cookies.contains(where: { $0.name == name && !$0.value.isEmpty }) {
                self.complete(with: cookies)
            }
        }
    }

    private func complete(with cookies: [HTTPCookie]) {
        let list: [[String: Any]] = cookies.map { cookie in
            [
                "name": cookie.name,
                "value": cookie.value,
                "domain": cookie.domain,
                "path": cookie.path
            ]
        }
        finish(.success(PluginJSON.encode(["cookies": list])))
    }

    @objc private func handleDone() {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            self?.complete(with: cookies)
        }
    }

    @objc private func handleCancel() {
        finish(.failure(PluginHostError(code: "cancelled", message: "已取消登录")))
    }

    private func finish(_ result: Result<String, PluginHostError>) {
        guard !finished else { return }
        finished = true
        pollTimer?.invalidate()
        pollTimer = nil
        let callback = completion
        completion = nil
        let dismiss = {
            guard let nav = self.navigation, nav.presentingViewController != nil else {
                self.navigation = nil
                self.webView = nil
                callback?(result)
                return
            }
            nav.dismiss(animated: true) {
                self.navigation = nil
                self.webView = nil
                callback?(result)
            }
        }
        if Thread.isMainThread { dismiss() } else { DispatchQueue.main.async(execute: dismiss) }
    }
}
