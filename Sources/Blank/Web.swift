import AppKit
import SwiftUI
import WebKit

/// Holds the web views. Only the page in front shows, and above it the little window of a page that loads ahead.
final class PageHostView: NSView {
    override var isFlipped: Bool { true }

    func show(front: Page?, preview: Page?, card: CGRect?, all: [WKWebView], inset: NSEdgeInsets) {
        for view in subviews where !all.contains(where: { $0 === view }) { view.removeFromSuperview() }
        for web in all {
            if web.superview !== self { web.isHidden = true; web.frame = bounds; addSubview(web) }
            if web === front?.web { settle(web, front?.zoom ?? 1, inset) }
            else if web === preview?.web, let card { lift(web, card) }
            else { if !web.isHidden { web.isHidden = true }; if web.frame.size != bounds.size { settle(web, 1, inset, hidden: true) } }
        }
    }
    private func settle(_ web: WKWebView, _ zoom: Double, _ inset: NSEdgeInsets, hidden: Bool = false) {
        if web.frame != bounds { web.frame = bounds }
        web.autoresizingMask = [.width, .height]
        if web.pageZoom != zoom { web.pageZoom = zoom }
        // The page reaches under the glass, but begins below the bar.
        if !NSEdgeInsetsEqual(web.obscuredContentInsets, inset) { web.obscuredContentInsets = inset }
        web.layer?.cornerRadius = 0
        if web.isHidden != hidden { web.isHidden = hidden }
    }
    private func lift(_ web: WKWebView, _ card: CGRect) {
        web.autoresizingMask = []
        web.obscuredContentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        web.pageZoom = card.width / 1280
        web.frame = card
        web.wantsLayer = true
        web.layer?.cornerRadius = 18; web.layer?.cornerCurve = .continuous; web.layer?.masksToBounds = true
        if subviews.last !== web { addSubview(web, positioned: .above, relativeTo: nil) }
        web.isHidden = false
    }
}

struct PageHost: NSViewRepresentable {
    let front: Page?, preview: Page?, card: CGRect?, all: [WKWebView], inset: NSEdgeInsets
    func makeNSView(context: Context) -> PageHostView { Browser.shared.host }
    func updateNSView(_ host: PageHostView, context: Context) { host.show(front: front, preview: preview, card: card, all: all, inset: inset) }
}

/// A sign-in window or the like. It shares its cookies with the page that opened it and can talk back to it.
@MainActor final class PopupWindow: NSObject, NSWindowDelegate {
    static var all: [PopupWindow] = []
    let window: NSWindow, web: WKWebView
    private var watcher: NSKeyValueObservation?

    init(_ web: WKWebView, size: CGSize) {
        self.web = web
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.contentView = web; window.delegate = self; window.title = "Blank"; window.center()
        // The title bar shows where you are, so you can tell a real sign-in page from a fake one.
        watcher = web.observe(\.url) { [weak self] web, _ in MainActor.assumeIsolated { if let host = web.url?.host() { self?.window.title = host } } }
        window.makeKeyAndOrderFront(nil)
        Self.all.append(self)
    }
    func windowWillClose(_ notification: Notification) {
        watcher = nil
        web.navigationDelegate = nil; web.uiDelegate = nil
        Self.all.removeAll { $0 === self }
    }
}

/// Gives the engine its key for everything in a profile: pages, pages that are closing, and the background helpers of sites
/// (service workers), which belong to no page. Without an answer here, WebKit turns to the keychain and macOS asks for a password.
final class SiteKeys: NSObject {
    static let shared = SiteKeys()
    @MainActor static var asked = 0
    @MainActor static func look(after store: WKWebsiteDataStore) {
        let set = NSSelectorFromString("set_delegate:"), get = NSSelectorFromString("_delegate")
        guard store.responds(to: set), store.responds(to: get), store.perform(get)?.takeUnretainedValue() !== shared else { return }
        store.perform(set, with: shared)
    }
    /// WebKit asks for this by name. See Store.siteKey.
    @objc(webCryptoMasterKey:) func key(_ answer: @escaping (NSData?) -> Void) { MainActor.assumeIsolated { Self.asked += 1; answer(Store.siteKey as NSData) } }
}

/// Answers everything that web pages ask of the browser.
@MainActor final class WebDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    private var browser: Browser { Browser.shared }
    private var kept: [Page] = []               // Pages that only live until their download is done.
    private var places: [ObjectIdentifier: URL] = [:]

    /// The plain web view of macOS doesn't tell sites how new its engine is, so some take it for a very old browser. The
    /// engine comes with Safari, so this adds that version, and Blank's own name, so that a site can always tell what this is.
    static let agent: String = {
        let safari = Bundle(path: "/Applications/Safari.app")?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return (safari.map { "Version/\($0) Safari/605.1.15 " } ?? "") + "Blank/\(Browser.version)"
    }()

    func make(blocking: Bool, links: Bool, size: CGSize) -> WKWebView {
        let how = WKWebViewConfiguration()
        SiteKeys.look(after: browser.cookies)
        how.websiteDataStore = browser.cookies
        how.applicationNameForUserAgent = Self.agent
        how.preferences.javaScriptCanOpenWindowsAutomatically = false   // Only right after a click.
        how.preferences.isElementFullscreenEnabled = true
        how.preferences.inactiveSchedulingPolicy = .none                // A page that loads ahead isn't on screen yet.
        how.preferences.setValue(true, forKey: "developerExtrasEnabled")
        if how.preferences.responds(to: NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")) { how.preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback") }
        return finish(WKWebView(frame: CGRect(origin: .zero, size: size == .zero ? CGSize(width: 1280, height: 800) : size), configuration: how), blocking, links)
    }
    private func finish(_ web: WKWebView, _ blocking: Bool, _ links: Bool) -> WKWebView {
        let controller = web.configuration.userContentController
        Blocker.shared.apply(to: controller, blocking: blocking, links: links)
        controller.add(self, contentWorld: .world(name: "blank"), name: "blank")
        controller.addScriptMessageHandler(Passkeys.shared, contentWorld: .page, name: "blankPasskeys")
        web.navigationDelegate = self; web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        web.isInspectable = true
        return web
    }
    func keep(_ page: Page) { kept.append(page) }

    /* ---------- links under the mouse, from page.js, and sign-in forms, from login.js ---------- */
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let said = message.body as? [String: Any], let kind = said["kind"] as? String else { return }
        if kind == "seen" {
            if message.frameInfo.isMainFrame, let at = said["at"] as? Double, let web = message.webView, let page = browser.page(for: web) { page.painted = Date(timeIntervalSince1970: at / 1000) }
            return
        }
        if ["form", "field", "away", "user", "login", "gone"].contains(kind) {
            // Which site this is comes from the engine, never from the page.
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, origin.protocol == "https", let web = message.webView, let page = browser.page(for: web) else { return }
            return Vault.shared.heard(kind, said, page: page, host: origin.host)
        }
        guard let url = said["url"] as? String,
              let web = message.webView, let page = browser.page, page.web === web else { return }
        switch kind {
        case "hover":
            guard browser.suggestions.isEmpty, let x = said["x"] as? Double, let y = said["y"] as? Double, let w = said["w"] as? Double, let h = said["h"] as? Double else { return }
            let scale = page.zoom * web.magnification
            browser.warm(url, link: CGRect(x: x * scale, y: y * scale + browser.inset.top, width: w * scale, height: h * scale))
        case "leave": browser.leaveLink()
        case "open": if Address.isWeb(url) { if said["newTab"] as? Bool == true { browser.openTab(url, behind: true) } else { browser.go(url) } }
        default: break
        }
    }

    /* ---------- going somewhere ---------- */
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .allow }
        let page = browser.page(for: webView), early = page?.early == true
        if action.shouldPerformDownload { return early ? .cancel : .download }
        // A file from this Mac, but only if you opened one yourself.
        if url.isFileURL { return page?.url.hasPrefix("file://") == true ? .allow : .cancel }
        if !["http", "https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "") {
            if !early, action.targetFrame?.isMainFrame != false { openOutside(url) }
            return .cancel
        }
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command) || action.buttonNumber == 4 {
            browser.openTab(url.absoluteString, behind: true)
            return .cancel
        }
        if action.targetFrame?.isMainFrame == true, let page { browser.started(page) }
        return .allow
    }
    private func openOutside(_ url: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return }
        let alert = NSAlert()
        alert.messageText = "Open this link in \(app.deletingPathExtension().lastPathComponent)?"
        alert.addButton(withTitle: "Open"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let told = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        guard told.hasPrefix("attachment") || !response.canShowMIMEType else { return .allow }
        // Resting the mouse on a link must never save a file.
        if let preview = browser.preview, preview.page.web === webView {
            browser.downloads.insert(preview.url)
            browser.dropPreview()
            return .cancel
        }
        return .download
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { if let page = browser.page(for: webView) { browser.arrived(page, webView.url?.absoluteString ?? page.url) } }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { if let page = browser.page(for: webView) { browser.finished(page) } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // Stopped, or turned into a download.
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        if let page = browser.page(for: webView) { browser.failed(page, error.localizedDescription) }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { if let page = browser.page(for: webView) { browser.failed(page, "This page crashed.") } }

    /// The older way, in case a macOS doesn't know SiteKeys.
    @objc(_webCryptoMasterKeyForWebView:) func siteKey(_ webView: WKWebView) -> NSData { Store.siteKey as NSData }
    /// WebKit tells this for each address that the rules acted on.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:) func ruled(_ webView: WKWebView, list: NSString, action: NSObject, url: NSURL) {
        if action.responds(to: NSSelectorFromString("blockedLoad")), action.value(forKey: "blockedLoad") as? Bool == true { browser.countBlocked(browser.page(for: webView)) }
    }

    /* ---------- new windows ---------- */
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if browser.page(for: webView)?.early == true { return nil }
        let url = action.request.url?.absoluteString ?? ""
        let sized = windowFeatures.width != nil || windowFeatures.height != nil
        configuration.userContentController = WKUserContentController()
        let web = finish(WKWebView(frame: browser.host.bounds, configuration: configuration), browser.blocks(url), browser.prefs.preload && !sized)
        if sized {
            let size = CGSize(width: max(360, windowFeatures.width?.doubleValue ?? 520), height: max(360, windowFeatures.height?.doubleValue ?? 680))
            _ = PopupWindow(web, size: size)
        } else { browser.adopt(web, url: url, behind: action.modifierFlags.contains(.command)) }
        return web
    }
    func webViewDidClose(_ webView: WKWebView) {
        if let popup = PopupWindow.all.first(where: { $0.web === webView }) { popup.window.close() } else { browser.close(web: webView) }
    }

    /* ---------- questions from pages ---------- */
    private func quiet(_ web: WKWebView) -> Bool { browser.page(for: web).map { $0 !== browser.page } ?? false }
    private func alert(_ frame: WKFrameInfo, _ text: String, cancel: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "\(frame.securityOrigin.host) says"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        if cancel { alert.addButton(withTitle: "Cancel") }
        return alert
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        if !quiet(webView) { _ = alert(frame, message, cancel: false).runModal() }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        !quiet(webView) && alert(frame, message, cancel: true).runModal() == .alertFirstButtonReturn
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        if quiet(webView) { return nil }
        let alert = alert(frame, prompt, cancel: true), field = NSTextField(frame: CGRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        if quiet(webView) { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        quiet(webView) ? .deny : .prompt
    }

    /* ---------- downloads ---------- */
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { begin(download, webView) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { begin(download, webView) }
    private func begin(_ download: WKDownload, _ web: WKWebView) {
        download.delegate = self
        if let page = browser.page(for: web) { browser.becameDownload(page) }
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let name = (suggestedFilename as NSString).lastPathComponent
        var place = folder.appendingPathComponent(name), count = 1
        while FileManager.default.fileExists(atPath: place.path) {
            let base = (name as NSString).deletingPathExtension, kind = (name as NSString).pathExtension
            place = folder.appendingPathComponent("\(base) (\(count))" + (kind.isEmpty ? "" : ".\(kind)")); count += 1
        }
        places[ObjectIdentifier(download)] = place
        browser.say("Downloading \(place.lastPathComponent)")
        return place
    }
    func downloadDidFinish(_ download: WKDownload) {
        let place = places.removeValue(forKey: ObjectIdentifier(download))
        browser.say("Saved \(place?.lastPathComponent ?? "the file")", file: place)
        end(download)
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        places.removeValue(forKey: ObjectIdentifier(download))
        browser.say("The download didn't finish")
        end(download)
    }
    private func end(_ download: WKDownload) {
        kept.removeAll { page in if page.web === download.webView || download.webView == nil { page.close(); return true }; return false }
    }
}
