import AppKit
import CryptoKit
import LocalAuthentication
import WebKit

/// A way to sign in without a password. The key is made inside this Mac's security chip and never leaves it, so what is kept here
/// only works on this Mac, and only after Touch ID or your Mac password.
struct Passkey: Codable, Identifiable, Hashable { var id: String, site: String, name: String, user: Data, key: Data, at: Double }

extension Data {
    var text64: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    init?(text64 text: String) {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}

/// Answers passkey.js the way a security key would (WebAuthn, https://www.w3.org/TR/webauthn-3/).
@MainActor final class Passkeys: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = Passkeys()
    typealias Key = SecureEnclave.P256.Signing.PrivateKey
    struct Refusal: Error { var kind: String, text: String }
    private static let no = Refusal(kind: "NotAllowedError", text: "The passkey was cancelled or isn't available.")
    private var current: (id: String, context: LAContext)?
    private var told: (site: String, at: Date)?
    private var browser: Browser { Browser.shared }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        // Which site is asking comes from the engine, never from the page.
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == "https", let web = message.webView, let said = message.body as? [String: Any], let kind = said["kind"] as? String, let id = said["id"] as? String else { return (nil, "no") }
        if kind == "able" { return (["able": Vault.shared.usable && SecureEnclave.isAvailable], nil) }
        if kind == "cancel" { if current?.id == id { stop() }; return (nil, nil) }
        do {
            // Only for the page you are looking at, never for one that loads ahead.
            guard browser.page?.web === web || PopupWindow.all.contains(where: { $0.web === web }), browser.page(for: web)?.early != true else { throw Self.no }
            let host = origin.host.lowercased(), site = (said["site"] as? String)?.lowercased() ?? host
            guard Self.fits(site, host) else { throw Refusal(kind: "SecurityError", text: "This site can't use passkeys of \(site).") }
            guard let challenge = said["challenge"] as? String, let known = said["known"] as? [String] else { throw Self.no }
            let place = "https://\(host)" + (origin.port == 0 || origin.port == 443 ? "" : ":\(origin.port)")
            guard Vault.shared.usable else { browser.say("Private keeps nothing, so it has no passkeys"); throw Self.no }
            stop()
            if kind == "create" { return (try await create(said, id, site, place, challenge, known), nil) }
            if kind == "get" { return (try await get(id, site, place, challenge, known, web), nil) }
            return (nil, "no")
        } catch {
            let why = error as? Refusal ?? Self.no
            return (["error": why.kind, "text": why.text], nil)
        }
    }
    private func stop() { current?.context.invalidate(); current = nil }

    /// A site may use passkeys of its own address and of the one above it (login.site.com and site.com), but not of a whole ending like "com" or "github.io".
    static func fits(_ site: String, _ host: String) -> Bool {
        if site == host { return !host.isEmpty }
        let number = host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
        return !number && host.hasSuffix("." + site) && !isEnding(site)
    }
    /// macOS knows the list of shared endings. Without its answer, every parent address counts as one.
    static func isEnding(_ name: String) -> Bool {
        guard name.contains("."), let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CFHostIsDomainTopLevel") else { return true }
        return unsafeBitCast(found, to: (@convention(c) (CFString) -> Bool).self)(name as CFString)
    }
    private static func clean(_ text: String) -> String { String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init).prefix(60)) }

    private func access() -> SecAccessControl? { Lock.access(asks: Vault.shared.asks) }
    /// Touch ID or your Mac password, each time anew. The window says which site it is for.
    private func approve(_ id: String, _ why: String) async throws -> LAContext {
        let context = LAContext(), profile = browser.profile.id
        current = (id, context)
        defer { if current?.id == id { current = nil } }
        if Vault.shared.asks {
            guard let access = access(), (try? await context.evaluateAccessControl(access, operation: .useKeySign, localizedReason: why)) == true else { throw Self.no }
        }
        guard current?.id == id, profile == browser.profile.id else { throw Self.no }
        return context
    }
    private static func client(_ kind: String, _ challenge: String, _ place: String) throws -> Data {
        // The challenge goes back exactly as it came, so only its own letters may be in it.
        guard let raw = Data(text64: challenge), !raw.isEmpty else { throw no }
        return Data(#"{"type":"webauthn.\#(kind)","challenge":"\#(raw.text64)","origin":"\#(place)","crossOrigin":false}"#.utf8)
    }

    private static func start(_ site: String, _ flags: UInt8) -> Data {
        var data = Data(SHA256.hash(data: Data(site.utf8)))
        data.append(contentsOf: [flags, 0, 0, 0, 0])
        return data
    }

    private func create(_ said: [String: Any], _ id: String, _ site: String, _ place: String, _ challenge: String, _ known: [String]) async throws -> [String: Any] {
        guard let kinds = said["kinds"] as? [Int], kinds.contains(-7) else { throw Refusal(kind: "NotSupportedError", text: "Blank can't make the kind of key this site wants.") }
        guard said["attachment"] as? String != "cross-platform" else { browser.say("Blank can't use security keys yet"); throw Self.no }
        guard let user = (said["user"] as? String).flatMap({ Data(text64: $0) }), (1...64).contains(user.count) else { throw Self.no }
        let name = Self.clean((said["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? said["display"] as? String ?? ""), client = try Self.client("create", challenge, place)
        _ = try await approve(id, "create a passkey for \(site)" + (name.isEmpty ? "" : " as \(name)"))
        if Vault.shared.passkeys(site).contains(where: { known.contains($0.id) }) { throw Refusal(kind: "InvalidStateError", text: "There is a passkey for this account already.") }
        guard let access = access(), let key = try? Key(accessControl: access) else { browser.say("This Mac couldn't make a passkey"); throw Self.no }
        let raw = Data((0..<32).map { _ in UInt8.random(in: 0...255) }), point = key.publicKey.x963Representation
        // The public key as COSE writes it: EC2, ES256, P-256, x and y.
        var cose = Data([0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20])
        cose.append(point[1..<33]); cose.append(contentsOf: [0x22, 0x58, 0x20]); cose.append(point[33..<65])
        // Which site, "you were here and it was you", a counter that stays at zero, no maker, the name of the key, the key.
        var auth = Self.start(site, 0x45)
        auth.append(Data(count: 16)); auth.append(contentsOf: [0, 32]); auth.append(raw); auth.append(cose)
        var object = Data([0xa3, 0x63])
        object.append(Data("fmt".utf8)); object.append(0x64); object.append(Data("none".utf8))
        object.append(0x67); object.append(Data("attStmt".utf8)); object.append(0xa0)
        object.append(0x68); object.append(Data("authData".utf8)); object.append(contentsOf: [0x58, UInt8(auth.count)]); object.append(auth)
        guard Vault.shared.keep(Passkey(id: raw.text64, site: site, name: name, user: user, key: key.dataRepresentation, at: Date().timeIntervalSince1970)) else { throw Self.no }
        browser.say("Passkey for \(site) saved in \(browser.profile.name)")
        return ["id": raw.text64, "client": client.text64, "auth": auth.text64, "object": object.text64, "key": key.publicKey.derRepresentation.text64]
    }

    private func get(_ id: String, _ site: String, _ place: String, _ challenge: String, _ known: [String], _ web: WKWebView) async throws -> [String: Any] {
        let mine = Vault.shared.passkeys(site).filter { known.isEmpty || known.contains($0.id) }.sorted { $0.at > $1.at }, client = try Self.client("get", challenge, place)
        guard !mine.isEmpty else { elsewhere(site, web); throw Self.no }
        guard let one = mine.count == 1 ? mine[0] : pick(mine, site) else { throw Self.no }
        let context = try await approve(id, "sign in to \(site)" + (one.name.isEmpty ? "" : " as \(one.name)"))
        let auth = Self.start(site, 0x05), blob = one.key
        var bytes = auth; bytes.append(Data(SHA256.hash(data: client)))
        let signed = bytes
        nonisolated(unsafe) let opened = context
        guard let signature = await Task.detached(operation: { try? Key(dataRepresentation: blob, authenticationContext: opened).signature(for: signed).derRepresentation }).value else {
            browser.say("This passkey can't be opened. It was made on another Mac."); throw Self.no
        }
        return ["id": one.id, "client": client.text64, "auth": auth.text64, "signature": signature.text64, "user": one.user.text64]
    }
    /// The site wants a passkey that isn't here. If it is one that macOS keeps, only a browser that Apple has approved can open it, so offer the nearest one.
    private func elsewhere(_ site: String, _ web: WKWebView) {
        guard Vault.shared.asks, let url = web.url, Address.isWeb(url.absoluteString) else { return }
        // Once per visit, however often the page asks.
        guard told?.site != site || Date().timeIntervalSince(told?.at ?? .distantPast) > 20 else { return browser.say("There is no passkey for \(site) in Blank") }
        let alert = NSAlert()
        alert.messageText = "No passkey for \(site) in Blank"
        alert.informativeText = "If yours is saved on your Mac, it only opens in Safari and other browsers that Apple has approved.\n\nTo use one in Blank, sign in another way first and then add a passkey in the site's settings."
        alert.addButton(withTitle: "Open in Safari"); alert.addButton(withTitle: "Cancel")
        let yes = alert.runModal() == .alertFirstButtonReturn
        told = (site, Date())
        if yes, let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") { NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration()) }
    }
    private func pick(_ list: [Passkey], _ site: String) -> Passkey? {
        let alert = NSAlert(), menu = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 260, height: 26))
        alert.messageText = "Sign in to \(site) as"
        for (index, one) in list.enumerated() { menu.menu?.addItem(withTitle: one.name.isEmpty ? "Passkey \(index + 1)" : one.name, action: nil, keyEquivalent: "") }
        alert.accessoryView = menu
        alert.addButton(withTitle: "Continue"); alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn && list.indices.contains(menu.indexOfSelectedItem) ? list[menu.indexOfSelectedItem] : nil
    }
}
