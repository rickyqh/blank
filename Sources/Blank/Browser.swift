import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// One live web page.
@MainActor @Observable final class Page: Identifiable {
    let id = UUID()
    var url: String
    var title: String
    var icon: String?
    var web: WKWebView?
    var loading = false
    var progress = 0.0
    var ms: Int?                // Until everything had loaded.
    var painted: Date?          // When it first showed something.
    /// How long you waited to see it. A page that was there before your click took no time.
    var wait: Int? {
        if ms == 0 { return 0 }
        guard let painted else { return ms }
        return min(ms ?? .max, max(0, Int(painted.timeIntervalSince(started) * 1000)))
    }
    var error: String?
    var blocked = 0
    var hasLogin = false       // It shows a sign-in form.
    var fresh = false          // The form is for a new account.
    var canBack = false
    var canForward = false
    var zoom = 1.0
    var started = Date()
    @ObservationIgnored var asked = false       // You asked for this address, and nothing has arrived yet.
    @ObservationIgnored var committed = false   // It has shown something.
    @ObservationIgnored var early = false       // It loads ahead of a click, so it stays silent.
    @ObservationIgnored var moving = false      // Going back or forward.
    @ObservationIgnored var blocking = true
    @ObservationIgnored var watchers: [NSKeyValueObservation] = []

    init(url: String, title: String = "") { self.url = url; self.title = title.isEmpty ? Address.host(url) : title }

    func watch(_ web: WKWebView) {
        self.web = web
        watchers = [
            web.observe(\.title) { [weak self] web, _ in MainActor.assumeIsolated { if let title = web.title, !title.isEmpty { self?.title = title; Browser.shared.learnTitle(self) } } },
            web.observe(\.url) { [weak self] web, _ in MainActor.assumeIsolated { if let self, self.committed, let url = web.url, Address.isWeb(url.absoluteString) { self.url = url.absoluteString; Browser.shared.saveSession() } } },
            web.observe(\.estimatedProgress) { [weak self] web, _ in MainActor.assumeIsolated { self?.progress = web.estimatedProgress } },
            web.observe(\.isLoading) { [weak self] web, _ in MainActor.assumeIsolated { self?.loading = web.isLoading } },
            web.observe(\.canGoBack) { [weak self] web, _ in MainActor.assumeIsolated { self?.canBack = web.canGoBack } },
            web.observe(\.canGoForward) { [weak self] web, _ in MainActor.assumeIsolated { self?.canForward = web.canGoForward } }
        ]
    }
    func close() {
        watchers = []
        guard let web else { return }
        self.web = nil
        web.stopLoading(); web.navigationDelegate = nil; web.uiDelegate = nil
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.removeFromSuperview()
    }
}

/// A tab is a stack of pages. A page that loaded ahead of your click goes on top, and the one before it stays alive below,
/// so Back is instant too.
@MainActor @Observable final class Tab: Identifiable {
    let id = UUID()
    var stack: [Page] = []
    var at = -1
    var page: Page? { stack.indices.contains(at) ? stack[at] : nil }
}

/// A page that loads while the mouse rests on its link.
struct Preview { var page: Page; var url: String; var link: CGRect?; var shown = false }

struct Suggestion: Identifiable, Hashable {
    var id: String { url }
    var url: String
    var title: String
    var detail = ""
    var search = false
    var icon: String? = nil
}

enum Address {
    static func host(_ url: String) -> String { URL(string: url)?.host() ?? "" }
    static func short(_ url: String) -> String { if url.hasPrefix("file://") { return URL(string: url)?.lastPathComponent ?? "" }; let name = host(url); return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name }
    /// The whole address without its https://, for reading.
    static func plain(_ url: String) -> String {
        var text = url.removingPercentEncoding ?? url
        for start in ["https://", "http://", "www.", "file://"] where text.hasPrefix(start) { text.removeFirst(start.count) }
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }
    static func isWeb(_ url: String) -> Bool { let url = url.lowercased(); return url.hasPrefix("http://") || url.hasPrefix("https://") }
    static let signIn: Set<String> = ["accounts.google.com", "accounts.youtube.com", "myaccount.google.com", "login.microsoftonline.com", "login.live.com", "appleid.apple.com", "idmsa.apple.com"]
    static func isSignIn(_ url: String) -> Bool { signIn.contains(host(url)) }

    /// What you typed, as an address, or else as a search.
    static func resolve(_ typed: String, _ engine: SearchEngine) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if isWeb(text) { return URL(string: text)?.absoluteString }
        if !text.contains(where: \.isWhitespace) {
            if text.range(of: #"^(localhost|(\d{1,3}\.){3}\d{1,3})(:\d+)?([/?#]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil { return "http://" + text }
            if text.range(of: #"^[^/?#@]+\.[\p{L}-]{2,}\.?(:\d+)?([/?#]|$)"#, options: .regularExpression) != nil, let url = URL(string: "https://" + text) { return url.absoluteString }
        }
        return engine.search(text)
    }
}

/// Everything that Blank does. The views only show it.
@MainActor @Observable final class Browser {
    static let shared = Browser()
    static let version = "3.0"
    /// Brings the window back if it was closed, tucked away or hidden. SwiftUI gives this to the app when it starts.
    @ObservationIgnored var openWindow: (() -> Void)?
    /// A link or a page from another app.
    func open(outside urls: [URL]) {
        openWindow?()
        NSApp.activate()
        begin()
        for url in urls where Address.isWeb(url.absoluteString) || url.isFileURL { if page == nil { go(url.absoluteString) } else { openTab(url.absoluteString) } }
    }
    /// macOS asks you once more itself.
    func makeDefault() {
        // If there are more copies of Blank on this Mac, links go to this one.
        LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "https") { error in
            Task { @MainActor in Browser.shared.say(error == nil ? "Links now open in Blank" : "Blank isn't the default browser. You can choose it in System Settings, under Desktop & Dock.") }
        }
    }
    private static let keptPages = 4

    private(set) var tabs: [Tab] = []
    private(set) var active = Tab()
    var prefs: Prefs = Store.read("settings.json", Prefs()) { didSet { if prefs != oldValue { let now = prefs; Store.save("settings.json") { now } } } }
    private(set) var profiles: [Profile] = [.main]
    private(set) var profile = Profile.main
    @ObservationIgnored private(set) var cookies = WKWebsiteDataStore.default()
    @ObservationIgnored private var resting: [String: (tabs: [Tab], active: Tab, closed: [String])] = [:]   // Tabs of the other profiles.
    @ObservationIgnored private var ready: WKWebView?       // An empty page, made ahead, so that opening one starts at once.
    var showOverview = false
    private(set) var pictures: [UUID: NSImage] = [:]
    var showHistory = false
    var showNewProfile = false
    private(set) var visits: [String: Visit] = Store.read("visits.json", [:])
    @ObservationIgnored private(set) var seen: [String: Seen] = Store.read("pages.json", [:])
    private(set) var preview: Preview?
    private(set) var suggestions: [Suggestion] = []
    var chosen = 0 { didSet { if chosen != oldValue, suggestions.indices.contains(chosen) { ahead(suggestions[chosen].url, after: 150) } } }
    var typed = ""
    var focusAddress = 0        // Goes up each time the address bar should take the keyboard.
    var finding = false
    var findText = ""
    var findMissing = false
    var focusFind = 0
    var showSettings = false
    var showShield = false
    private(set) var note: String?
    private(set) var noteFile: URL?
    var barMiddle: CGFloat = 16     // Where the window buttons are, from the top. The bar lines up with them.
    @ObservationIgnored var flat = false     // Only for the pictures that the check draws.
    var barHeight: CGFloat { max(17, barMiddle) + 19 }
    var photo: NSImage?
    @ObservationIgnored let host = PageHostView()
    @ObservationIgnored let web = WebDelegate()
    @ObservationIgnored private var closed: [String] = []
    @ObservationIgnored private var previewEnd: Task<Void, Never>?
    @ObservationIgnored private var suggesting: Task<Void, Never>?
    @ObservationIgnored private var aheadOf: Task<Void, Never>?
    @ObservationIgnored private var noteEnd: Task<Void, Never>?
    @ObservationIgnored var downloads: Set<String> = []     // Links that turned out to be files, so never load ahead.
    @ObservationIgnored private var began = false
    @ObservationIgnored private var blockedNow = 0
    @ObservationIgnored private var counting: Task<Void, Never>?

    var page: Page? { active.page }
    var engine: SearchEngine { SearchEngine.named(prefs.engine) }
    /// How much of a page lies under the bar. It still shows through the glass there. Nothing at all if the bar hides.
    var inset: NSEdgeInsets { NSEdgeInsets(top: prefs.hideDock ? 0 : barHeight, left: 0, bottom: 0, right: 0) }

    /* ---------- start and end ---------- */
    func begin() {
        guard !began else { return }
        began = true
        photo = NSImage(contentsOf: Store.file("photo"))
        let known: SavedProfiles = Store.read("profiles.json", SavedProfiles(), older: false)
        profiles = known.list.isEmpty ? [.main] : known.list
        if let last = profiles.first(where: { $0.id == known.current }), last.id != "main" { take(last) } else { profile = profiles.first { $0.id == "main" } ?? .main; restore() }
        Task {
            await Blocker.shared.load()
            // Pages that opened before the rules were ready get them now.
            for page in tabs.flatMap(\.stack) { if let web = page.web { Blocker.shared.apply(to: web.configuration.userContentController, blocking: page.blocking, links: prefs.preload) } }
            wake(active); prepare()
        }
        Vault.shared.load()
        SiteKeys.look(after: cookies)       // Helpers of sites can wake up before there is a page.
    }
    private func restore() {
        let saved: SavedSession = Store.read("session.json", SavedSession(), older: false)
        for item in saved.tabs {
            let tab = Tab()
            if let url = item.url, Address.isWeb(url) { tab.stack = [Page(url: url, title: item.title ?? "")]; tab.at = 0; tab.page?.icon = icon(url) }
            tabs.append(tab)
        }
        if tabs.isEmpty { tabs = [Tab()] }
        active = tabs.indices.contains(saved.active) ? tabs[saved.active] : tabs[0]
    }
    /// Making a web view takes a moment, so the next one is always there already.
    private func prepare() {
        guard ready == nil else { return }
        Task { try? await Task.sleep(for: .milliseconds(400)); guard ready == nil else { return }
            let next = web.make(blocking: true, links: prefs.preload, size: host.bounds.size)
            // An empty page wakes its engine, which saves some 60 ms later, and it already connects to where you search.
            next.loadHTMLString("<link rel=preconnect href='https://\(Address.host(engine.address))'>", baseURL: nil)
            ready = next
        }
    }
    private func freshWeb(blocking: Bool) -> WKWebView {
        defer { prepare() }
        if blocking, let web = ready, !web.isLoading, web.configuration.websiteDataStore === cookies { ready = nil; return web }
        return web.make(blocking: blocking, links: prefs.preload, size: host.bounds.size)
    }

    /* ---------- profiles ---------- */
    private func take(_ next: Profile) {
        profile = next; Store.profile = next
        cookies = next.id == "main" ? .default() : next.isPrivate ? .nonPersistent() : UUID(uuidString: next.id).map { WKWebsiteDataStore(forIdentifier: $0) } ?? .nonPersistent()
        SiteKeys.look(after: cookies)
        ready = nil
        var usual = Prefs(); usual.hue = next.hue
        if next.isPrivate { usual.scene = "plain"; usual.adsAllowed = prefs.adsAllowed; usual.engine = prefs.engine }
        prefs = Store.read("settings.json", usual)
        visits = Store.read("visits.json", [:]); seen = Store.read("pages.json", [:]); closed = []
        tabs = []
        if let rest = resting.removeValue(forKey: next.id) { tabs = rest.tabs; active = rest.active; closed = rest.closed } else { restore() }
        Vault.shared.load()
    }
    func change(to next: Profile) {
        guard next.id != profile.id else { return }
        dropPreview(); endTyping(); finding = false; showOverview = false; showHistory = false
        Store.flush()
        for page in tabs.flatMap(\.stack) { page.web?.setAllMediaPlaybackSuspended(true) }
        if profile.isPrivate { for page in tabs.flatMap(\.stack) { page.close() } } else { resting[profile.id] = (tabs, active, closed) }
        withAnimation(.smooth(duration: 0.35)) { take(next) }
        for page in tabs.flatMap(\.stack) { page.web?.setAllMediaPlaybackSuspended(false); if page.asked { page.close() } }
        wake(active); prepare(); saveProfiles()
        say(next.isPrivate ? "Private: nothing is kept when you leave" : "Now in \(next.name)")
    }
    func addProfile(_ name: String, _ hue: Double) {
        let new = Profile(id: UUID().uuidString, name: name.trimmingCharacters(in: .whitespaces), hue: hue)
        profiles.append(new)
        change(to: new)
    }
    func removeProfile() {
        let old = profile
        guard old.id != "main", !old.isPrivate, let id = UUID(uuidString: old.id) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete the profile \(old.name)?"
        alert.informativeText = "Its sign-ins, saved passwords, history, favourites and tabs go too. This can't be undone."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        change(to: profiles.first { $0.id == "main" } ?? .main)
        for page in resting.removeValue(forKey: old.id)?.tabs.flatMap(\.stack) ?? [] { page.close() }
        profiles.removeAll { $0.id == old.id }
        saveProfiles(); Store.forget(old)
        // WebKit only lets go once the last page of it is gone.
        Task { try? await Task.sleep(for: .seconds(3)); WKWebsiteDataStore.remove(forIdentifier: id) { error in if let error { print("Profile data stayed: \(error)") } } }
    }
    private func saveProfiles() {
        let now = SavedProfiles(list: profiles, current: profile.isPrivate ? "main" : profile.id)
        let own = Store.profile
        Store.profile = .main; Store.save("profiles.json") { now }; Store.profile = own
    }
    func saveSession() {
        Store.save("session.json") { [self] in
            SavedSession(active: tabs.firstIndex { $0 === active } ?? 0, tabs: tabs.map { SavedTab(url: $0.page?.url, title: $0.page?.title) })
        }
    }

    /* ---------- pages ---------- */
    func page(for web: WKWebView) -> Page? {
        if let preview, preview.page.web === web { return preview.page }
        for tab in tabs { if let page = tab.stack.first(where: { $0.web === web }) { return page } }
        return nil
    }
    private func tab(with page: Page) -> Tab? { tabs.first { $0.stack.contains { $0 === page } } }
    func blocks(_ url: String) -> Bool { !prefs.adsAllowed.contains(Address.host(url)) && !Address.isSignIn(url) }
    func icon(_ url: String) -> String? { visits[Address.host(url)]?.icon }

    private func load(_ page: Page, _ url: String, early: Bool = false) {
        guard let address = URL(string: url) else { page.error = "That isn't an address"; return }
        if Address.host(page.url) != Address.host(url) { page.title = Address.short(url) }
        page.url = url; page.icon = icon(url); page.error = nil; page.ms = nil; page.painted = nil; page.asked = true; page.early = early; page.started = Date(); page.loading = true
        if page.web == nil {
            page.blocking = blocks(url)
            page.watch(freshWeb(blocking: page.blocking))
            if early { page.web?.setAllMediaPlaybackSuspended(true) }
        }
        setBlocking(page, url)
        if address.isFileURL { page.web?.loadFileURL(address, allowingReadAccessTo: address.deletingLastPathComponent()) } else { page.web?.load(URLRequest(url: address)) }
    }
    func setBlocking(_ page: Page, _ url: String) {
        let on = blocks(url)
        guard on != page.blocking, let web = page.web else { return }
        page.blocking = on
        Blocker.shared.apply(to: web.configuration.userContentController, blocking: on, links: prefs.preload)
    }
    private func wake(_ tab: Tab) { if let page = tab.page, page.web == nil, page.error == nil { load(page, page.url) } }
    private func cutForward(_ tab: Tab) {
        guard tab.stack.count > tab.at + 1 else { return }
        for page in tab.stack[(tab.at + 1)...] { page.close() }
        tab.stack.removeSubrange((tab.at + 1)...)
    }

    /* ---------- tabs ---------- */
    @discardableResult func openTab(_ url: String? = nil, behind: Bool = false) -> Tab {
        let tab = Tab()
        insert(tab, behind: behind)
        if let url { go(url, in: tab) }
        saveSession()
        return tab
    }
    private func insert(_ tab: Tab, behind: Bool) {
        withAnimation(.smooth(duration: 0.25)) {
            tabs.insert(tab, at: (tabs.firstIndex { $0 === active } ?? tabs.count - 1) + 1)
            if !behind { active = tab }
        }
    }
    /// A page opened a window of its own. It becomes a tab that can still talk to that page.
    func adopt(_ web: WKWebView, url: String, behind: Bool) {
        let tab = Tab(), page = Page(url: url)
        page.watch(web); page.asked = true
        tab.stack = [page]; tab.at = 0
        insert(tab, behind: behind)
    }
    func go(_ url: String, in tab: Tab? = nil) {
        let tab = tab ?? active
        endTyping()
        let ready = takePreview(url)
        if ready != nil || tab.page == nil {
            cutForward(tab)
            let page = ready ?? Page(url: url)
            tab.stack.append(page); tab.at = tab.stack.count - 1
            if ready == nil { load(page, url) }
            let old = tab.at - Self.keptPages
            if old >= 0 { tab.stack[old].close() }
        } else if let page = tab.page { load(page, url) }
        if ready == nil { dropPreview() }     // It loads something you didn't pick, so it would only slow this down.
        if tab === active { focusPage() }
        saveSession()
    }
    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        dropPreview()
        if let url = tab.page?.url, Address.isWeb(url) { closed = closed.suffix(19) + [url] }
        withAnimation(.smooth(duration: 0.25)) {
            tabs.remove(at: index)
            if tabs.isEmpty { tabs = [Tab()] }
            if active === tab { active = tabs[min(index, tabs.count - 1)]; Vault.shared.spot = nil }
        }
        wake(active)
        for page in tab.stack { page.close() }
        saveSession()
    }
    func close(web: WKWebView) { if let page = page(for: web), let tab = tab(with: page) { close(tab) } }
    func activate(_ tab: Tab) {
        guard tab !== active else { return }
        dropPreview(); endTyping(); finding = false; Vault.shared.spot = nil
        withAnimation(.smooth(duration: 0.2)) { active = tab }
        wake(tab); focusPage(); saveSession()
    }
    func activate(number: Int) { if number == 9, let last = tabs.last { activate(last) } else if tabs.indices.contains(number - 1) { activate(tabs[number - 1]) } }
    func step(_ by: Int) { if let index = tabs.firstIndex(where: { $0 === active }) { activate(tabs[(index + by + tabs.count) % tabs.count]) } }
    func newTab() { if page != nil { openTab() }; editAddress() }
    func reopen() { if let url = closed.popLast() { openTab(url) } }
    func home() {
        guard page != nil, let index = tabs.firstIndex(where: { $0 === active }) else { return }
        dropPreview(); endTyping(); finding = false
        let old = active
        active = Tab(); tabs[index] = active
        for page in old.stack { page.close() }
        saveSession()
    }
    func editAddress() { focusAddress += 1 }
    func focusPage() { DispatchQueue.main.async { [self] in if let web = page?.web, let window = web.window { window.makeFirstResponder(web) } } }

    var canBack: Bool { page?.canBack == true || active.at > 0 }
    var canForward: Bool { page?.canForward == true || active.at + 1 < active.stack.count }
    func move(_ by: Int) {
        guard let page else { return }
        dropPreview()
        if by < 0 ? page.canBack : page.canForward {
            page.moving = true
            if by < 0 { page.web?.goBack() } else { page.web?.goForward() }
        } else if active.stack.indices.contains(active.at + by) {
            active.at += by
            wake(active); focusPage(); saveSession()
        }
    }
    func reload(hard: Bool = false) {
        guard let page else { return }
        if page.error != nil || page.web == nil { load(page, page.url) } else if hard { page.web?.reloadFromOrigin() } else { page.web?.reload() }
    }
    func zoom(_ by: Double) {
        guard let page else { return }
        page.zoom = by == 0 ? 1 : min(4, max(0.3, page.zoom * by))
        page.web?.pageZoom = page.zoom
    }

    /* ---------- what pages report ---------- */
    func started(_ page: Page) { if !page.asked { page.started = Date(); page.ms = nil; page.painted = nil } }
    func arrived(_ page: Page, _ url: String) {
        page.committed = true; page.asked = false; page.error = nil; page.ms = nil; page.painted = nil; page.blocked = 0
        if Address.isWeb(url) { page.url = url; page.icon = icon(url); setBlocking(page, url) }
        Vault.shared.arrived(page)
        if page.early { return }
        if let tab = tab(with: page), tab.page === page, !page.moving { cutForward(tab) }
        page.moving = false
        remember(url); saveSession()
    }
    func finished(_ page: Page) {
        page.ms = Int(Date().timeIntervalSince(page.started) * 1000)
        page.web?.evaluateJavaScript("(document.querySelector('link[rel~=icon]')?.href || new URL('/favicon.ico', location.href).href)") { [weak self, weak page] found, _ in
            MainActor.assumeIsolated {
                guard let self, let page, let icon = found as? String, icon.hasPrefix("http") || icon.hasPrefix("data:"), icon.count < 2000 else { return }
                page.icon = icon
                self.visits[Address.host(page.url)]?.icon = icon
            }
        }
    }
    func failed(_ page: Page, _ why: String) {
        if preview?.page === page { return dropPreview() }
        page.loading = false; page.asked = false; page.error = why
    }
    /// A link that gives a file has no page to show, so go back to where it was.
    func becameDownload(_ page: Page) {
        page.loading = false; page.asked = false
        guard !page.committed, let tab = tab(with: page), let index = tab.stack.firstIndex(where: { $0 === page }) else { return }
        tab.stack.remove(at: index)
        tab.at = min(tab.at, tab.stack.count - 1)
        web.keep(page)
        if tab.page != nil { wake(tab) } else if tabs.count > 1 { close(tab) }
    }
    /// A page full of ads blocks hundreds in a second, so the total only moves once a second.
    func countBlocked(_ page: Page?) {
        page?.blocked += 1; blockedNow += 1
        guard counting == nil else { return }
        counting = Task { try? await Task.sleep(for: .seconds(1)); prefs.blocked += blockedNow; blockedNow = 0; counting = nil }
    }
    func learnTitle(_ page: Page?) { if let page, page.committed, !page.early { seen[page.url]?.title = page.title } }
    func say(_ text: String, file: URL? = nil) {
        withAnimation { note = text; noteFile = file }
        noteEnd?.cancel()
        noteEnd = Task { try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled { withAnimation { note = nil; noteFile = nil } } }
    }

    /* ---------- loading ahead ---------- */
    func warm(_ url: String, link: CGRect? = nil) {
        guard prefs.preload, Address.isWeb(url), !Address.isSignIn(url), !downloads.contains(url) else { return }
        previewEnd?.cancel()
        if preview?.url != url {
            dropPreview()
            let page = Page(url: url)
            preview = Preview(page: page, url: url, link: link)
            load(page, url, early: true)
        }
        preview?.link = link
        // Worked out first: Swift stops the app if something is read while it is being changed.
        let fits = prefs.previews && card != nil
        withAnimation(.smooth(duration: 0.18)) { preview?.shown = fits }
        endPreview(after: link == nil ? 20 : 30)
    }
    func leaveLink() { guard preview != nil else { return }; preview?.shown = false; endPreview(after: 8) }
    private func endPreview(after seconds: Double) {
        previewEnd?.cancel()
        previewEnd = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { dropPreview() } }
    }
    func dropPreview() { previewEnd?.cancel(); let old = preview; preview = nil; old?.page.close() }
    private func takePreview(_ url: String) -> Page? {
        guard let ready = preview, ready.url == url, ready.page.error == nil else { return nil }
        previewEnd?.cancel(); preview = nil
        let page = ready.page
        page.early = false
        page.web?.setAllMediaPlaybackSuspended(false)
        page.ms = page.loading ? nil : 0    // Loaded before the click.
        page.started = Date()
        if page.committed { remember(page.url) }
        return page
    }
    /// Where the little window goes: under the link or above it, and never over it.
    var card: CGRect? {
        guard let link = preview?.link else { return nil }
        let area = host.bounds.size, size = CGSize(width: 460, height: 288), head: CGFloat = 40
        let x = min(max(12, link.midX - size.width / 2), area.width - size.width - 12)
        let below = link.maxY + 12 + head, above = link.minY - 12 - size.height
        if below + size.height < area.height - inset.bottom - 8 { return CGRect(origin: CGPoint(x: x, y: below), size: size) }
        if above - head > inset.top { return CGRect(origin: CGPoint(x: x, y: above), size: size) }
        return nil
    }

    /* ---------- typing ---------- */
    func remember(_ url: String) {
        guard !profile.isPrivate, Address.isWeb(url), let address = URL(string: url), let name = address.host() else { return }
        let now = Date().timeIntervalSince1970 * 1000
        var visit = visits[name] ?? Visit()
        visit.count += 1; visit.at = now
        visit.origin = "\(address.scheme ?? "https")://\(name)" + (address.port.map { ":\($0)" } ?? "")
        visits[name] = visit
        if !Address.isSignIn(url), url.count < 500 {
            var page = seen[url] ?? Seen()
            page.count += 1; page.at = now
            seen[url] = page
            if seen.count > 3000 { for old in seen.sorted(by: { $0.value.at < $1.value.at }).prefix(600) { seen[old.key] = nil } }
            Store.save("pages.json") { [self] in seen }
        }
        if visits.count > 2000 { for old in visits.sorted(by: { $0.value.at < $1.value.at }).prefix(500) { visits[old.key] = nil } }
        Store.save("visits.json") { [self] in visits }
    }
    /// The rest of a site's name, for a site you have been to. It also starts loading, while you are still typing.
    func complete(_ text: String) -> String? {
        let typed = text, text = text.lowercased()
        guard text.count > 1, let best = visits.values.filter({ Address.short($0.origin).hasPrefix(text) }).max(by: { $0.count < $1.count }) else { return nil }
        // Enter opens this site now, so don't search for the letters.
        if typed.count < Address.short(best.origin).count { aheadOf?.cancel() }
        if text.count > 2 { warm(best.origin + "/") }
        return Address.short(best.origin)
    }
    func suggest(_ text: String) {
        typed = text; chosen = 0
        suggesting?.cancel(); aheadOf?.cancel()
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { suggestions = []; return }
        let engine = engine, week = Date().timeIntervalSince1970 * 1000 - 7 * 86_400_000
        let score = { (page: Seen) in page.count + (page.at > week ? 3 : 0) }
        let known = seen.filter { url, page in let hay = (url + " " + page.title).lowercased(); return words.allSatisfy(hay.contains) }
            .sorted { score($0.value) > score($1.value) }.prefix(4)
            .map { Suggestion(url: $0.key, title: $0.value.title.isEmpty ? Address.short($0.key) : $0.value.title, detail: Address.short($0.key), icon: icon($0.key)) }
        let search = Suggestion(url: engine.search(text), title: text, detail: engine.name, search: true)
        let target = Address.resolve(text, engine) ?? search.url
        let isAddress = target != search.url
        let first = isAddress ? [Suggestion(url: target, title: text, detail: "Open site", icon: icon(target))] : [search]
        suggestions = unique(first + known + (isAddress ? [search] : []))
        // When you stop typing for a moment, the search already begins. If you then press Enter, it is there.
        if !isAddress, text.trimmingCharacters(in: .whitespaces).count > 2 { ahead(target, after: 300) }
        guard !isAddress, prefs.suggest else { return }
        suggesting = Task {
            var place = URLComponents(string: "https://suggestqueries.google.com/complete/search")!
            place.queryItems = [URLQueryItem(name: "client", value: "firefox"), URLQueryItem(name: "oe", value: "utf-8"), URLQueryItem(name: "q", value: text)]
            guard let (data, _) = try? await URLSession.shared.data(from: place.url!), !Task.isCancelled,
                  let answer = try? JSONSerialization.jsonObject(with: data) as? [Any], answer.count > 1, let words = answer[1] as? [String] else { return }
            let more = words.filter { $0.lowercased() != text.lowercased() }.prefix(7 - known.count).map { Suggestion(url: engine.search($0), title: $0, search: true) }
            if typed == text, !suggestions.isEmpty { suggestions = unique(first + known + more) }
        }
    }
    private func unique(_ list: [Suggestion]) -> [Suggestion] { var had: Set<String> = []; return list.filter { had.insert($0.url).inserted } }
    func submit(_ text: String) {
        if chosen > 0, suggestions.indices.contains(chosen) { return go(suggestions[chosen].url) }
        if let site = visits.values.first(where: { Address.short($0.origin) == text.lowercased() }) { return go(site.origin + "/") }
        if let url = Address.resolve(text, engine) { go(url) }
    }
    /// Loads what Enter or a click would open, unless you go on typing.
    func ahead(_ url: String, after wait: Int) {
        aheadOf?.cancel()
        guard prefs.preload, preview?.url != url else { return }
        aheadOf = Task { try? await Task.sleep(for: .milliseconds(wait)); if !Task.isCancelled { warm(url) } }
    }
    func endTyping() { suggesting?.cancel(); aheadOf?.cancel(); suggestions = []; typed = ""; chosen = 0 }

    /* ---------- buttons ---------- */
    var pinned: Bool { prefs.pins.contains { $0.url == page?.url } }
    func togglePin() {
        guard let page, Address.isWeb(page.url) else { return }
        if pinned { prefs.pins.removeAll { $0.url == page.url } } else {
            prefs.pins.append(Pin(url: page.url, title: String(page.title.prefix(60))))
            prefs.hidden.removeAll { $0 == Address.host(page.url) }
        }
    }
    /// The sites on the home page: your favourites, then those you open most.
    var tiles: [Pin] {
        var list = prefs.pins, taken = Set(list.map { Address.host($0.url) }).union(prefs.hidden)
        for (name, visit) in visits.sorted(by: { $0.value.count > $1.value.count }) where list.count < 8 {
            if Address.isSignIn(visit.origin) || !taken.insert(name).inserted { continue }
            list.append(Pin(url: visit.origin + "/", title: (Address.short(visit.origin).split(separator: ".").first.map(String.init) ?? name).capitalized))
        }
        return Array(list.prefix(12))
    }
    func drop(_ tile: Pin) { withAnimation { prefs.pins.removeAll { $0.url == tile.url }; prefs.hidden.append(Address.host(tile.url)) } }
    func toggleAds() {
        guard let page, !Address.isSignIn(page.url) else { return }
        let name = Address.host(page.url)
        if prefs.adsAllowed.contains(name) { prefs.adsAllowed.removeAll { $0 == name } } else { prefs.adsAllowed.append(name) }
        setBlocking(page, page.url); page.web?.reload()
    }
    func find(back: Bool = false) {
        guard let web = page?.web, !findText.isEmpty else { return }
        let how = WKFindConfiguration()
        how.backwards = back; how.wraps = true
        web.find(findText, configuration: how) { [weak self] result in self?.findMissing = !result.matchFound }
    }
    func startFind() { if page != nil { finding = true; focusFind += 1 } }
    func endFind() { finding = false; findMissing = false; focusPage() }
    func printPage() {
        guard let web = page?.web, let window = web.window else { return }
        let job = web.printOperation(with: .shared)
        job.view?.frame = web.bounds
        job.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    func savePDF() {
        guard let page, let web = page.web else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = page.title.replacingOccurrences(of: "/", with: "-") + ".pdf"
        guard panel.runModal() == .OK, let place = panel.url else { return }
        web.createPDF { [weak self] result in
            MainActor.assumeIsolated {
                if case .success(let data) = result, (try? data.write(to: place)) != nil { self?.say("Saved \(place.lastPathComponent)", file: place) } else { self?.say("The PDF couldn't be saved") }
            }
        }
    }
    func popOutVideo() {
        let script = "(() => { const video = [...document.querySelectorAll('video')].filter(one => one.readyState > 0).sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0]; if (!video) return false; video.webkitSetPresentationMode(video.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture'); return true })()"
        page?.web?.evaluateJavaScript(script) { [weak self] found, _ in MainActor.assumeIsolated { if found as? Bool != true { self?.say("There's no video playing here") } } }
    }
    /// Small pictures of the live pages, for the view of all tabs.
    func toggleOverview() {
        for tab in tabs {
            guard let page = tab.page, let web = page.web else { continue }
            let how = WKSnapshotConfiguration()
            how.snapshotWidth = 640
            web.takeSnapshot(with: how) { [weak self] picture, _ in MainActor.assumeIsolated { if let picture { self?.pictures[page.id] = picture } } }
        }
        withAnimation(.smooth(duration: 0.3)) { showOverview.toggle() }
    }
    func copyLink() { if let page { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(page.url, forType: .string); say("Link copied") } }
    /// Pages you have been to, newest first.
    func history(_ text: String) -> [Suggestion] {
        let words = text.lowercased().split(separator: " ")
        return seen.filter { url, page in words.isEmpty || { let hay = (url + " " + page.title).lowercased(); return words.allSatisfy(hay.contains) }() }
            .sorted { $0.value.at > $1.value.at }.prefix(200)
            .map { Suggestion(url: $0.key, title: $0.value.title.isEmpty ? Address.short($0.key) : $0.value.title, detail: Self.when($0.value.at), icon: icon($0.key)) }
    }
    private static func when(_ at: Double) -> String { Date(timeIntervalSince1970: at / 1000).formatted(.relative(presentation: .named)) }
    func pickPhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]; panel.message = "Pick a background for the home page"
        guard panel.runModal() == .OK, let url = panel.url, let picture = NSImage(contentsOf: url) else { return }
        try? FileManager.default.removeItem(at: Store.file("photo"))
        try? FileManager.default.copyItem(at: url, to: Store.file("photo"))
        photo = picture; prefs.scene = "photo"
    }
    func clearData() {
        let alert = NSAlert()
        alert.messageText = "Clear all history, cookies and site data?"
        alert.informativeText = "You will be signed out of every site. This can't be undone."
        alert.addButton(withTitle: "Clear").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        visits = [:]; seen = [:]; closed = []
        Store.save("visits.json") { [String: Visit]() }; Store.save("pages.json") { [String: Seen]() }
        cookies.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            MainActor.assumeIsolated { self?.reload(); self?.say("Everything is cleared") }
        }
    }
}
