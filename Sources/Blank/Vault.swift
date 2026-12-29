import AppKit
import CryptoKit
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// A saved sign-in. The site and the name can be read, so that Blank knows when to offer it. The password can't.
struct Login: Codable, Identifiable, Hashable { var id = UUID().uuidString; var site: String; var user: String; var sealed = Data(); var at: Double = 0 }

/// How passwords are locked. The key is made inside this Mac's security chip and never leaves it. Anyone may lock something
/// with its public half, so saving asks nothing. Only the chip can open it again, and it wants Touch ID or your Mac password first.
enum Lock {
    typealias Key = SecureEnclave.P256.KeyAgreement.PrivateKey
    static func access(asks: Bool) -> SecAccessControl? {
        SecAccessControlCreateWithFlags(nil, asks ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, asks ? [.privateKeyUsage, .userPresence] : .privateKeyUsage, nil)
    }
    static func make(asks: Bool) throws -> Data {
        guard SecureEnclave.isAvailable, let access = access(asks: asks) else { throw CocoaError(.featureUnsupported) }
        return try Key(accessControl: access).dataRepresentation
    }
    private static func mix(_ secret: SharedSecret, _ once: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: once, sharedInfo: Data("blank passwords 1".utf8), outputByteCount: 32)
    }
    /// The label is part of the lock, so a password can't be moved to another site by changing the file.
    static func seal(_ text: String, key: Data, label: String) throws -> Data {
        let open = try Key(dataRepresentation: key).publicKey, once = P256.KeyAgreement.PrivateKey(), mine = once.publicKey.x963Representation
        let box = try AES.GCM.seal(Data(text.utf8), using: mix(try once.sharedSecretFromKeyAgreement(with: open), mine), authenticating: Data(label.utf8))
        guard let all = box.combined else { throw CocoaError(.coderInvalidValue) }
        return mine + all
    }
    static func open(_ sealed: Data, key: Data, label: String, context: LAContext?) throws -> String {
        guard sealed.count > 65 else { throw CocoaError(.coderInvalidValue) }
        let mine = Data(sealed.prefix(65)), own = try Key(dataRepresentation: key, authenticationContext: context)
        let secret = try own.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: mine))
        return String(decoding: try AES.GCM.open(AES.GCM.SealedBox(combined: Data(sealed.dropFirst(65))), using: mix(secret, mine), authenticating: Data(label.utf8)), as: UTF8.self)
    }
}

/// The passwords of the profile you are in. Each profile has its own file and its own key.
@MainActor @Observable final class Vault {
    static let shared = Vault()
    struct File: Codable { var key: Data?; var logins: [Login] = []; var never: [String] = []; var passkeys: [Passkey]? }
    struct Offer: Equatable { var site: String, user: String, pass: String, update: Bool }
    struct Spot: Equatable { var box: CGRect, fresh: Bool }

    private(set) var file = File()
    private(set) var isOpen = false
    var offer: Offer?           // "Save this password?"
    var spot: Spot?             // The sign-in field that you clicked.
    var showMenu = false
    var showList = false { didSet { if !showList { lock() } } }
    @ObservationIgnored var asks = true     // Only the check turns this off, for a key of its own that it throws away.
    @ObservationIgnored private var context: LAContext?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var waiting: (offer: Offer, page: Page, at: Date)?
    @ObservationIgnored private var names: [String: String] = [:]           // Typed on the page before the password.
    @ObservationIgnored private var known: [String: SHA256.Digest] = [:]    // Saved or filled in since Blank opened, so there is nothing to ask.
    private var browser: Browser { Browser.shared }
    var usable: Bool { !browser.profile.isPrivate }

    private init() {
        // Locks itself again when the Mac sleeps or its screen locks.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Vault.shared.lock() } }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in MainActor.assumeIsolated { Vault.shared.lock() } }
    }

    /* ---------- the file ---------- */
    func load() {
        lock()
        file = File(); offer = nil; spot = nil; waiting = nil; names = [:]; known = [:]; showMenu = false; showList = false
        let place = Store.place("passwords.json")
        guard usable, !Store.checking, FileManager.default.fileExists(atPath: place.path) else { return }
        if let data = try? Data(contentsOf: place), let saved = try? JSONDecoder().decode(File.self, from: data) { file = saved; return }
        // Never write over passwords that can't be read right now.
        try? FileManager.default.moveItem(at: place, to: place.deletingLastPathComponent().appendingPathComponent("passwords-damaged-\(Int(Date().timeIntervalSince1970)).json"))
        browser.say("The passwords of this profile couldn't be read. The old file is still there.")
    }
    /// Takes the change only if it also reached the disk.
    private func store(_ new: File) -> Bool {
        guard usable else { return false }
        if !Store.checking {
            let place = Store.place("passwords.json")
            guard let data = try? JSONEncoder().encode(new), (try? data.write(to: place, options: .atomic)) != nil else { browser.say("The password couldn't be saved"); return false }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: place.path)
        }
        file = new
        return true
    }

    /* ---------- opening ---------- */
    func lock() { closing?.cancel(); context?.invalidate(); context = nil; if isOpen { isOpen = false } }
    /// Asks for Touch ID or your Mac password, and then stays open for five minutes.
    func unlock(_ why: String) async -> Bool {
        if isOpen { return true }
        let new = LAContext()
        if asks {
            guard let access = Lock.access(asks: true) else { return false }
            let profile = browser.profile.id
            guard (try? await new.evaluateAccessControl(access, operation: .useKeyKeyExchange, localizedReason: why)) == true, profile == browser.profile.id else { return false }
        }
        context = new; isOpen = true
        closing?.cancel()
        closing = Task { try? await Task.sleep(for: .seconds(300)); if !Task.isCancelled { lock() } }
        return true
    }
    func read(_ login: Login, _ why: String) async -> String? {
        guard let key = file.key, await unlock(why) else { return nil }
        nonisolated(unsafe) let context = context
        let label = login.site + "\n" + login.id, sealed = login.sealed
        let text = await Task.detached { try? Lock.open(sealed, key: key, label: label, context: context) }.value
        if text == nil { browser.say("This password can't be opened. It was locked on another Mac, or its file changed.") }
        return text
    }

    /* ---------- keeping ---------- */
    static func site(_ host: String) -> String { let host = host.lowercased(); return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
    /// Only for exactly this site, so a page with a similar name gets nothing.
    func matches(_ url: String) -> [Login] {
        guard usable, url.lowercased().hasPrefix("https://") else { return [] }
        let site = Self.site(Address.host(url))
        return file.logins.filter { $0.site == site }.sorted { $0.at > $1.at }
    }
    @discardableResult func save(_ entries: [(site: String, user: String, pass: String)]) -> Bool {
        var new = file
        do {
            let key = try new.key ?? Lock.make(asks: asks)
            new.key = key
            for one in entries {
                var login = new.logins.first { $0.site == one.site && $0.user == one.user } ?? Login(site: one.site, user: one.user)
                login.sealed = try Lock.seal(one.pass, key: key, label: login.site + "\n" + login.id)
                login.at = Date().timeIntervalSince1970
                if let index = new.logins.firstIndex(where: { $0.id == login.id }) { new.logins[index] = login } else { new.logins.append(login) }
            }
        } catch { print("Passwords: \(error)"); browser.say("This Mac couldn't lock the password, so it isn't saved"); return false }
        guard store(new) else { return false }
        for one in entries { known[one.site + "\n" + one.user] = SHA256.hash(data: Data(one.pass.utf8)) }
        return true
    }
    func delete(_ login: Login) {
        let alert = NSAlert()
        alert.messageText = "Delete the password for \(login.site)?"
        alert.informativeText = (login.user.isEmpty ? "" : "Name: \(login.user). ") + "This can't be undone."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var new = file; new.logins.removeAll { $0.id == login.id }
        if store(new) { known[login.site + "\n" + login.user] = nil }
    }
    func acceptOffer(user: String) {
        guard let now = offer else { return }
        if save([(now.site, user.trimmingCharacters(in: .whitespaces), now.pass)]) { withAnimation { offer = nil }; browser.say("Password saved in \(browser.profile.name)") }
    }
    func neverOffer() {
        guard let now = offer else { return }
        var new = file; new.never.append(now.site); _ = store(new)
        withAnimation { offer = nil }
    }
    func passkeys(_ site: String) -> [Passkey] { usable ? (file.passkeys ?? []).filter { $0.site == site } : [] }
    /// A new passkey for the same account takes the place of the old one, as the site expects.
    func keep(_ passkey: Passkey) -> Bool {
        var new = file
        new.passkeys = (new.passkeys ?? []).filter { $0.site != passkey.site || $0.user != passkey.user } + [passkey]
        return store(new)
    }
    func delete(_ passkey: Passkey) {
        let alert = NSAlert()
        alert.messageText = "Delete the passkey for \(passkey.site)?"
        alert.informativeText = (passkey.name.isEmpty ? "" : "Name: \(passkey.name). ") + "You won't be able to sign in with it any more, so make sure you have another way in. This can't be undone."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var new = file; new.passkeys?.removeAll { $0.id == passkey.id }
        _ = store(new)
    }
    func askAgain() { var new = file; new.never = []; _ = store(new) }

    /* ---------- what login.js reports ---------- */
    func heard(_ kind: String, _ said: [String: Any], page: Page, host: String) {
        let site = Self.site(host), front = browser.page === page
        switch kind {
        case "form": page.hasLogin = true; page.fresh = said["fresh"] as? Bool ?? false
        case "field":
            guard front, usable, let x = said["x"] as? Double, let y = said["y"] as? Double, let w = said["w"] as? Double, let h = said["h"] as? Double else { return }
            let fresh = said["fresh"] as? Bool ?? false
            guard fresh || !matches(page.url).isEmpty else { return }
            leaving?.cancel()
            let scale = page.zoom * (page.web?.magnification ?? 1)
            spot = Spot(box: CGRect(x: x * scale, y: y * scale + browser.inset.top, width: w * scale, height: h * scale), fresh: fresh)
        case "away":
            // A moment later, because a click on the list itself also leaves the field.
            guard front, spot != nil else { return }
            leaving?.cancel()
            leaving = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { spot = nil } }
        case "user": names[site] = said["user"] as? String
        case "login":
            guard usable, !page.early, let pass = said["pass"] as? String, !pass.isEmpty, pass.count <= 500 else { return }
            var user = said["user"] as? String ?? ""
            if user.isEmpty { user = names[site] ?? "" }
            capture(page, site, user, pass)
        case "gone": page.hasLogin = false; if waiting?.page === page { show() }
        default: break
        }
    }
    private func capture(_ page: Page, _ site: String, _ typed: String, _ pass: String) {
        waiting = nil
        guard !file.never.contains(site) else { return }
        let here = file.logins.filter { $0.site == site }, digest = SHA256.hash(data: Data(pass.utf8))
        let user = typed.isEmpty && here.count == 1 ? here[0].user : typed
        if known[site + "\n" + user] == digest { return }
        // A strong password that was saved before there was a name gets its name now.
        if !user.isEmpty, known[site + "\n"] == digest, let index = file.logins.firstIndex(where: { $0.site == site && $0.user.isEmpty }), !here.contains(where: { $0.user == user }) {
            var new = file; new.logins[index].user = user
            if store(new) { known[site + "\n"] = nil; known[site + "\n" + user] = digest }
            return
        }
        waiting = (Offer(site: site, user: user, pass: pass, update: here.contains { $0.user == user }), page, Date())
    }
    /// The page moved on. If it shows the sign-in form again, the password was most likely wrong, so don't offer it.
    func arrived(_ page: Page) {
        page.hasLogin = false; page.fresh = false; if browser.page === page { spot = nil }
        guard let at = waiting?.at, waiting?.page === page else { return }
        Task {
            for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(500)); if !page.loading { break } }
            try? await Task.sleep(for: .milliseconds(1200))
            guard waiting?.at == at else { return }
            if page.hasLogin { waiting = nil } else { show() }
        }
    }
    private func show() {
        guard let ready = waiting else { return }
        waiting = nil
        guard Date().timeIntervalSince(ready.at) < 60 else { return }
        Task {
            // If the passwords are open anyway, see whether this one is saved already.
            if ready.offer.update, isOpen, let old = file.logins.first(where: { $0.site == ready.offer.site && $0.user == ready.offer.user }), await read(old, "") == ready.offer.pass { return }
            withAnimation(.smooth(duration: 0.3)) { offer = ready.offer }
        }
    }

    /* ---------- filling in ---------- */
    static let world = WKContentWorld.world(name: "blank")
    @discardableResult func fill(_ login: Login) async -> Bool {
        spot = nil; showMenu = false
        guard let page = browser.page, let web = page.web, matches(page.url).contains(login), let pass = await read(login, "fill in your password for \(login.site)"), browser.page === page else { return false }
        known[login.site + "\n" + login.user] = SHA256.hash(data: Data(pass.utf8))
        let done = (try? await web.callAsyncJavaScript("return blankLogin.fill(site, user, pass)", arguments: ["site": login.site, "user": login.user, "pass": pass], in: nil, contentWorld: Self.world)) as? Bool == true
        if !done { browser.say("There's no sign-in form on this page") } else { browser.focusPage() }
        return done
    }
    static func strong() -> String {
        let letters = Array("abcdefghijkmnopqrstuvwxyz"), capitals = Array("ABCDEFGHJKLMNPQRSTUVWXYZ"), digits = Array("23456789"), all = letters + capitals + digits
        var text = (0..<15).map { _ in all.randomElement()! } + [letters.randomElement()!, capitals.randomElement()!, digits.randomElement()!]
        text.shuffle()
        return [text[0..<6], text[6..<12], text[12..<18]].map { String($0) }.joined(separator: "-")
    }
    /// Puts a new strong password in and saves it at once, so that it can't get lost.
    func useStrong() async {
        spot = nil; showMenu = false
        guard usable, let page = browser.page, let web = page.web, page.url.lowercased().hasPrefix("https://") else { return }
        let site = Self.site(Address.host(page.url)), pass = Self.strong()
        guard let user = (try? await web.callAsyncJavaScript("return blankLogin.make(site, pass)", arguments: ["site": site, "pass": pass], in: nil, contentWorld: Self.world)) as? String else { return browser.say("There's no place for a new password here") }
        // The old password of this name stays, until the site has taken the new one.
        if file.logins.contains(where: { $0.site == site && $0.user == user }) { capture(page, site, user, pass); return }
        if save([(site, user, pass)]) { browser.say("Strong password filled in and saved") }
    }
    func copy(_ text: String, secret: Bool) {
        let board = NSPasteboard.general
        board.clearContents(); board.setString(text, forType: .string)
        guard secret else { return browser.say("Copied") }
        // Clipboard apps leave out what is marked like this.
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let count = board.changeCount
        browser.say("Password copied. It leaves the clipboard in a minute.")
        Task { try? await Task.sleep(for: .seconds(60)); if board.changeCount == count { board.clearContents() } }
    }

    /* ---------- in and out ---------- */
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = String.UnicodeScalarView(), quoted = false, before: Unicode.Scalar?
        for one in text.unicodeScalars {
            if one == "\u{FEFF}" { continue }
            if quoted { if one == "\"" { quoted = false } else { cell.append(one) } }
            else if one == "\"" { if before == "\"" { cell.append(one) }; quoted = true }
            else if one == "," { row.append(String(cell)); cell = .init() }
            else if one == "\n" { row.append(String(cell)); cell = .init(); rows.append(row); row = [] }
            else if one != "\r" { cell.append(one) }
            before = one
        }
        if !cell.isEmpty || !row.isEmpty { row.append(String(cell)); rows.append(row) }
        return rows
    }
    static func entries(_ text: String) -> [(site: String, user: String, pass: String)] {
        let rows = rows(text), head = rows.first?.map { $0.lowercased().trimmingCharacters(in: .whitespaces) } ?? []
        guard let url = head.firstIndex(where: { ["url", "website", "login_uri"].contains($0) }), let pass = head.firstIndex(where: { ["password", "login_password"].contains($0) }) else { return [] }
        let user = head.firstIndex { ["username", "login_username", "user"].contains($0) }
        return rows.dropFirst().compactMap { row in
            guard row.indices.contains(url), row.indices.contains(pass), !row[pass].isEmpty else { return nil }
            let place = row[url].contains("://") ? row[url] : "https://" + row[url], host = Address.host(place)
            return host.isEmpty || !Address.isWeb(place) ? nil : (site(host), user.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "", row[pass])
        }
    }
    func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]; panel.message = "Pick the .csv file that Chrome, Safari or another password app exported"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let list = (try? String(contentsOf: url, encoding: .utf8)).map(Self.entries) ?? []
        guard !list.isEmpty else { return browser.say("There are no passwords in that file") }
        guard save(list) else { return }
        let alert = NSAlert()
        alert.messageText = "\(list.count) passwords are now in \(browser.profile.name)"
        alert.informativeText = "The file \(url.lastPathComponent) still holds all of them for anyone to read. Move it to the Trash? Empty the Trash afterwards."
        alert.addButton(withTitle: "Move to Trash"); alert.addButton(withTitle: "Keep the File")
        if alert.runModal() == .alertFirstButtonReturn, (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) == nil { browser.say("The file couldn't be moved. Please delete it yourself.") }
    }
    func exportFile() async {
        let alert = NSAlert()
        alert.messageText = "Export all passwords of \(browser.profile.name)?"
        alert.informativeText = "The file isn't locked. Anyone who opens it can read every password, so delete it once you have used it."
        alert.addButton(withTitle: "Export…"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, await unlock("export your passwords") else { return }
        var lines = ["name,url,username,password"]
        for login in file.logins {
            guard let pass = await read(login, "export your passwords") else { return }
            lines.append([login.site, "https://\(login.site)/", login.user, pass].map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ","))
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]; panel.nameFieldStringValue = "Blank passwords.csv"
        guard panel.runModal() == .OK, let place = panel.url else { return }
        if (try? Data(lines.joined(separator: "\n").utf8).write(to: place, options: .atomic)) != nil {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: place.path)
            browser.say("Exported \(file.logins.count) passwords", file: place)
        } else { browser.say("The file couldn't be saved") }
    }
}

/* ---------- what you see of it ---------- */
/// Your sign-ins for this site, and a new strong password.
struct LoginMenu: View {
    let page: Page, fresh: Bool
    @State private var vault = Vault.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(vault.matches(page.url).prefix(6)) { login in
                MenuRow(picture: "key.fill", title: login.user.isEmpty ? "No name" : login.user, detail: login.site) { Task { await vault.fill(login) } }
            }
            if fresh { MenuRow(picture: "wand.and.stars", title: "Use a strong password", detail: "Filled in and saved for you") { Task { await vault.useStrong() } } }
            MenuRow(picture: "list.bullet", title: "All passwords…", detail: nil) { vault.spot = nil; vault.showMenu = false; withAnimation { vault.showList = true } }
        }
        .padding(6).frame(width: 290)
    }
}
struct MenuRow: View {
    let picture: String, title: String, detail: String?, action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: picture).font(.system(size: 13)).frame(width: 18).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: detail == nil ? 32 : 42).background(over ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 12)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { over = $0 }
    }
}
/// Under the sign-in field that you clicked.
struct SpotCard: View {
    @State private var browser = Browser.shared
    @State private var vault = Vault.shared
    var body: some View {
        if let spot = vault.spot, let page = browser.page {
            let area = browser.host.bounds.size, x = min(max(8, spot.box.minX), max(8, area.width - 300)), below = spot.box.maxY + 6
            LoginMenu(page: page, fresh: spot.fresh).glass(corner: 18)
                .offset(x: x, y: below + 150 < area.height ? below : max(browser.barHeight + 4, spot.box.minY - 150))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).transition(.opacity)
        }
    }
}
struct OfferCard: View {
    let offer: Vault.Offer
    @State private var user = ""
    @State private var vault = Vault.shared
    @State private var browser = Browser.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(offer.update ? "Update this password?" : "Save this password?").font(.system(size: 14, weight: .semibold))
                    Text("\(offer.site) · \(browser.profile.name)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            TextField("Name or email", text: $user).textFieldStyle(.roundedBorder)
            Text(String(repeating: "•", count: min(18, offer.pass.count))).font(.system(size: 13)).foregroundStyle(.secondary)
            HStack {
                Button("Never here") { vault.neverOffer() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button("Not Now") { withAnimation { vault.offer = nil } }
                Button(offer.update ? "Update" : "Save") { vault.acceptOffer(user: user) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(16).frame(width: 310).glass(corner: 22)
        .onAppear { user = offer.user }
    }
}
struct VaultView: View {
    @State private var vault = Vault.shared
    @State private var browser = Browser.shared
    @State private var text = ""
    @State private var clear: [String: String] = [:]    // The passwords you asked to see.
    @State private var adding = false
    @State private var site = ""
    @State private var user = ""
    @State private var pass = ""
    private func leave() { withAnimation { vault.showList = false } }
    private var found: [Login] {
        let text = text.lowercased()
        return vault.file.logins.filter { text.isEmpty || $0.site.contains(text) || $0.user.lowercased().contains(text) }.sorted { ($0.site, $0.user) < ($1.site, $1.user) }
    }
    private var keys: [Passkey] {
        let text = text.lowercased()
        return (vault.file.passkeys ?? []).filter { text.isEmpty || $0.site.contains(text) || $0.name.lowercased().contains(text) }.sorted { ($0.site, $0.name) < ($1.site, $1.name) }
    }
    private var host: String { Vault.site(Address.host(site.contains("://") ? site : "https://" + site.trimmingCharacters(in: .whitespaces))) }
    private func add() { guard host.contains("."), !pass.isEmpty else { return }; if vault.save([(host, user, pass)]) { site = ""; user = ""; pass = ""; withAnimation { adding = false } } }
    var body: some View {
        ZStack {
            Color.black.opacity(0.12).contentShape(.rect).onTapGesture(perform: leave)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: vault.isOpen ? "lock.open.fill" : "lock.fill").foregroundStyle(.tint)
                    TextField("Search the passwords of \(browser.profile.name)", text: $text).textFieldStyle(.plain).onExitCommand(perform: leave)
                    Button("Add", systemImage: "plus") { withAnimation { adding.toggle() } }.labelStyle(.iconOnly)
                    Menu("More", systemImage: "ellipsis") {
                        Button("Import from Chrome, Safari or a File…") { vault.importFile() }
                        Button("Export…") { Task { await vault.exportFile() } }.disabled(vault.file.logins.isEmpty)
                        Button("Ask Again on Sites Set to Never") { vault.askAgain() }.disabled(vault.file.never.isEmpty)
                        Button("Lock Now") { vault.lock() }.disabled(!vault.isOpen)
                    }
                    .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                    Button("Close", systemImage: "xmark", action: leave).labelStyle(.iconOnly)
                }
                .font(.system(size: 14))
                if adding {
                    HStack(spacing: 8) {
                        TextField("Site", text: $site); TextField("Name or email", text: $user); SecureField("Password", text: $pass).onSubmit(add)
                        Button("Save", action: add).buttonStyle(.borderedProminent).disabled(!host.contains(".") || pass.isEmpty)
                    }
                    .textFieldStyle(.roundedBorder)
                }
                if found.isEmpty && keys.isEmpty {
                    VStack(spacing: 10) {
                        Text(text.isEmpty ? "No passwords in this profile yet" : "Nothing found").font(.system(size: 15, weight: .semibold))
                        if text.isEmpty {
                            Text("Sign in to a site and Blank offers to save it, or bring yours over from another browser.").foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 330)
                            Button("Import…") { vault.importFile() }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView { LazyVStack(spacing: 2) { ForEach(keys) { row($0) }; ForEach(found) { row($0) } } }
                }
                Text("Locked by this Mac's security chip. Opens with Touch ID or your Mac password.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(18).frame(width: 580, height: 480).glass(corner: 26)
        }
        .onChange(of: vault.isOpen) { if !vault.isOpen { clear = [:] } }
    }
    private func row(_ key: Passkey) -> some View {
        HStack(spacing: 10) {
            SiteIcon(address: browser.visits[key.site]?.icon ?? browser.visits["www." + key.site]?.icon, name: key.site, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(key.site).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(key.name.isEmpty ? "No name" : key.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Label("Passkey", systemImage: "person.badge.key.fill").font(.system(size: 11)).foregroundStyle(.secondary)
            BarButton("Delete", "trash") { vault.delete(key) }
        }
        .padding(.horizontal, 8).frame(height: 44)
    }
    private func row(_ login: Login) -> some View {
        HStack(spacing: 10) {
            SiteIcon(address: browser.visits[login.site]?.icon ?? browser.visits["www." + login.site]?.icon, name: login.site, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(login.site).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(login.user.isEmpty ? "No name" : login.user).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let shown = clear[login.id] { Text(shown).font(.system(size: 12, design: .monospaced)).lineLimit(1).textSelection(.enabled) }
            HStack(spacing: 0) {
                BarButton(clear[login.id] == nil ? "Show" : "Hide", clear[login.id] == nil ? "eye" : "eye.slash") {
                    if clear[login.id] != nil { clear[login.id] = nil } else { Task { if let pass = await vault.read(login, "show your password for \(login.site)") { clear[login.id] = pass } } }
                }
                BarButton("Copy the name", "person") { vault.copy(login.user, secret: false) }
                BarButton("Copy the password", "doc.on.doc") { Task { if let pass = await vault.read(login, "copy your password for \(login.site)") { vault.copy(pass, secret: true) } } }
                BarButton("Delete", "trash") { vault.delete(login) }
            }
        }
        .padding(.horizontal, 8).frame(height: 44)
    }
}
