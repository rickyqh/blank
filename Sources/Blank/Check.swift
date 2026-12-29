import AppKit
import SwiftUI
import WebKit

/// `Blank --check` tries the important parts without a window and prints what works. The build runs it each time.
@MainActor enum Check {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            Task { try? await Task.sleep(for: .seconds(170)); print("CHECK  took too long"); exit(2) }
            var bad = 0
            @MainActor func say(_ name: String, _ good: Bool, _ more: String = "") { if !good { bad += 1 }; print("CHECK \(good ? "ok  " : "BAD ") \(name)\(more.isEmpty ? "" : ": \(more)")") }

            let from = Date()
            await Blocker.shared.load()
            say("ad rules", Blocker.shared.lists.count == 2, "\(Blocker.shared.lists.count) of 2 lists in \(String(format: "%.1f", Date().timeIntervalSince(from))) s \(Blocker.shared.problems.joined(separator: ", "))")
            say("scripts", !Blocker.text("page", "js").isEmpty && !Blocker.text("youtube", "js").isEmpty)

            let delegate = WebDelegate()
            @MainActor func open(_ blocking: Bool, _ html: String, _ base: String, wait: Double = 6) async -> WKWebView {
                let web = delegate.make(blocking: blocking, links: true, size: CGSize(width: 1000, height: 700))
                web.loadHTMLString(html, baseURL: URL(string: base))
                try? await Task.sleep(for: .seconds(wait))
                return web
            }
            @MainActor func ask(_ web: WKWebView, _ script: String) async -> String { String(describing: (try? await web.evaluateJavaScript(script)) ?? "nothing") }

            let page = """
            <p>text <b id=bold>bold</b></p><div id="google_ads">ad box</div><script>window.got = {}</script>
            <script src="https://www.google-analytics.com/analytics.js" onload="got.tracker=1" onerror="got.tracker=0"></script>
            <script src="https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js" onload="got.ads=1" onerror="got.ads=0"></script>
            <script src="https://cdn.jsdelivr.net/npm/vue@3/dist/vue.global.prod.js" onload="got.normal=1" onerror="got.normal=0"></script>
            """
            let look = "JSON.stringify({ ...got, box: getComputedStyle(document.getElementById('google_ads')).display, bold: getComputedStyle(document.getElementById('bold')).display })"
            let on = await ask(await open(true, page, "https://example.com/"), look)
            say("ads blocked, page fine", on.contains("\"tracker\":0") && on.contains("\"ads\":0") && on.contains("\"normal\":1") && on.contains("\"box\":\"none\"") && !on.contains("\"bold\":\"none\""), on)
            let off = await ask(await open(false, page, "https://example.com/"), look)
            say("same page with blocking off", off.contains("\"tracker\":1") && off.contains("\"box\":\"block\""), off)

            let tube = await ask(await open(true, "<script>var ytInitialPlayerResponse = { adPlacements: [1], videoDetails: 7 }; window.later = JSON.parse('{\"playerResponse\":{\"adSlots\":[1],\"ok\":1}}')</script>", "https://www.youtube.com/watch?v=x", wait: 2),
                                 "JSON.stringify([ytInitialPlayerResponse, later])")
            say("YouTube ads taken out", !tube.contains("adPlacements") && !tube.contains("adSlots") && tube.contains("videoDetails") && tube.contains("ok"), tube)

            let key = await ask(await open(true, "<script>window.done = 'waiting'; (async () => { try { const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt']); const open = indexedDB.open('check', 1); open.onupgradeneeded = () => open.result.createObjectStore('keys'); open.onsuccess = () => { const put = open.result.transaction('keys', 'readwrite'); put.objectStore('keys').put(key, 'one'); put.oncomplete = () => { done = 'saved' }; put.onerror = () => { done = 'failed' } } } catch (error) { done = String(error) } })()</script>", "https://example.com/", wait: 3), "done")
            say("site keys without a password popup", key == "saved" && SiteKeys.asked > 0, "\(key), asked Blank \(SiteKeys.asked) times")
            // A closed page has nobody of its own to ask, just like the background helpers of a site.
            let orphan = await open(true, "x", "https://example.com/", wait: 1), before = SiteKeys.asked
            orphan.navigationDelegate = nil; orphan.uiDelegate = nil
            let late = (try? await orphan.callAsyncJavaScript("const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt']); return await new Promise(done => { const open = indexedDB.open('check2', 1); open.onupgradeneeded = () => open.result.createObjectStore('keys'); open.onerror = () => done('failed'); open.onsuccess = () => { const put = open.result.transaction('keys', 'readwrite'); put.objectStore('keys').put(key, 'one'); put.oncomplete = () => done('saved'); put.onerror = () => done('failed') } })", arguments: [:], in: nil, contentWorld: .page)) as? String
            say("the same without a page to ask", late == "saved" && SiteKeys.asked > before, "\(late ?? "nothing"), asked Blank \(SiteKeys.asked - before) times")
            say("user agent", true, await ask(await open(true, "x", "https://example.com/", wait: 1), "navigator.userAgent"))

            // Hovering a link, clicking it, going back, and closing, as in the real window.
            let browser = Browser.shared
            browser.prefs.preload = true; browser.prefs.previews = true
            browser.host.frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
            @MainActor func draw() { browser.host.show(front: browser.page, preview: browser.preview?.page, card: browser.preview?.shown == true ? browser.card : nil,
                                            all: browser.tabs.flatMap(\.stack).compactMap(\.web) + [browser.preview?.page.web].compactMap { $0 }, inset: browser.inset) }
            browser.openTab("https://example.com/")
            draw()
            try? await Task.sleep(for: .seconds(3))
            let link = CGRect(x: 300, y: 200, width: 120, height: 20)
            browser.warm("https://www.iana.org/", link: link)
            draw()
            say("hovering shows the page", browser.preview?.shown == true && browser.preview?.page.web?.isHidden == false)
            try? await Task.sleep(for: .seconds(4))
            browser.leaveLink(); draw()
            browser.warm("https://www.iana.org/", link: link); draw()
            browser.go("https://www.iana.org/"); draw()
            say("clicking it opens at once", browser.page?.ms == 0 && browser.page?.web?.frame == browser.host.bounds && browser.page?.web?.pageZoom == 1, "\(browser.page?.ms.map(String.init) ?? "still loading")")
            browser.move(-1); draw()
            say("back", browser.page?.url == "https://example.com/" && browser.page?.web != nil)
            browser.warm("https://www.iana.org/"); draw()
            browser.close(browser.active); draw(); browser.newTab(); browser.home(); draw()
            say("closing tabs", !browser.tabs.isEmpty && browser.preview == nil)

            // Typing: in the bar on a page, and in the search field at home, in a window that nobody sees.
            @MainActor func fields(_ view: NSView) -> [AddressField.Field] { (view as? AddressField.Field).map { [$0] } ?? view.subviews.flatMap(fields) }
            @MainActor func type(_ name: String, _ root: some View) async {
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let host = NSHostingView(rootView: root)
                window.contentView = host
                try? await Task.sleep(for: .seconds(1))
                guard let field = fields(host).first else { return say(name, false, "no field") }
                let middle = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
                let hit = host.hitTest(host.superview?.convert(middle, from: nil) ?? middle)
                window.makeFirstResponder(nil)
                try? await Task.sleep(for: .milliseconds(300))
                let took = window.makeFirstResponder(field)
                let atOnce = field.currentEditor() != nil
                try? await Task.sleep(for: .milliseconds(700))
                let editor = field.currentEditor() as? NSTextView
                let start = editor?.string ?? "-"
                for letter in "exam" { editor?.insertText(String(letter), replacementRange: editor?.selectedRange() ?? NSRange(location: 0, length: 0)); try? await Task.sleep(for: .milliseconds(60)) }
                try? await Task.sleep(for: .milliseconds(300))
                let text = field.currentEditor()?.string ?? "-"
                say(name, hit?.isDescendant(of: field) == true && field.currentEditor() != nil && text.hasPrefix("exam") && !browser.suggestions.isEmpty,
                    "click lands on \(hit.map { String(describing: Swift.type(of: $0)) } ?? "nothing"), took \(took), editor at once \(atOnce), later \(editor != nil), began with \"\(start)\", now \"\(text)\", \(browser.suggestions.count) suggestions")
                window.makeFirstResponder(nil); browser.endTyping(); window.close()
            }
            browser.openTab("https://example.com/"); try? await Task.sleep(for: .seconds(3))
            await type("typing in the bar", VStack { TopBar(); Spacer() })
            browser.openTab()
            await type("typing at home", HomeView())

            // Draws the bar with made-up tabs, to see whether everything fits.
            @MainActor func picture(_ file: String, _ width: CGFloat, _ height: CGFloat = 60, _ more: some View = EmptyView()) async {
                browser.flat = true; defer { browser.flat = false }
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.titlebarAppearsTransparent = true
                let host = NSHostingView(rootView: ZStack(alignment: .top) { VStack { TopBar(); Spacer() }; more }.ignoresSafeArea().background(Color(nsColor: .windowBackgroundColor)))
                host.sizingOptions = []
                window.contentView = host
                try? await Task.sleep(for: .seconds(1))
                host.layoutSubtreeIfNeeded()
                if let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: picture)
                    try? picture.representation(using: .png, properties: [:])?.write(to: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(file))
                }
                print("CHECK picture \(file): asked for \(width), got \(host.bounds.width)")
                window.close()
            }
            for tab in browser.tabs { browser.close(tab) }
            browser.go("https://example.com/")
            for site in ["https://www.iana.org/", "https://example.org/"] { browser.openTab(site) }
            try? await Task.sleep(for: .seconds(4))
            await picture("bar-wide.png", 1300); await picture("bar-small.png", 780)
            for _ in 0..<14 { browser.openTab() }
            browser.activate(browser.tabs[1])
            await picture("bar-many.png", 1300); await picture("bar-many-small.png", 780)
            for tab in browser.tabs { browser.close(tab) }

            // A search that begins while you are still typing.
            @MainActor func wait(_ page: Page?) async { for _ in 0..<100 { if page?.ms != nil { return }; try? await Task.sleep(for: .milliseconds(50)) } }
            browser.openTab("https://example.com/"); draw(); await wait(browser.page)
            browser.go(SearchEngine.all[0].search("tallest building in singapore")); draw(); await wait(browser.page)
            let plain = browser.page?.wait ?? -1, whole = browser.page?.ms ?? -1
            browser.openTab(); try? await Task.sleep(for: .seconds(2))
            browser.go(SearchEngine.all[0].search("deepest lake")); draw(); await wait(browser.page)
            say("a new tab with a page that is awake", browser.page?.ms != nil && browser.page?.web?.canGoBack == false && !browser.canBack, "seen after \(browser.page?.wait ?? -1) ms, all of it after \(browser.page?.ms ?? -1) ms")
            for text in ["how", "how big", "how big is", "how big is the moon"] { browser.suggest(text); try? await Task.sleep(for: .milliseconds(120)) }
            let calm = browser.preview == nil           // Nothing loads while the letters keep coming.
            try? await Task.sleep(for: .milliseconds(1800))
            let early = browser.preview?.url == SearchEngine.all[0].search("how big is the moon")
            browser.submit("how big is the moon"); draw()
            say("searching while you type", calm && early && browser.page?.wait == 0 && browser.preview == nil, "without it: seen after \(plain) ms, all of it after \(whole) ms. With it: \(browser.page?.wait.map(String.init) ?? "still loading")")
            browser.suggest("how big is mars"); try? await Task.sleep(for: .milliseconds(450)); browser.submit("how big is mars"); draw(); await wait(browser.page)
            say("Enter shortly after typing", browser.page?.ms != nil, "seen after \(browser.page?.wait ?? -1) ms")
            for tab in browser.tabs { browser.close(tab) }

            // Links from other apps.
            let place = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("links.txt")
            try? FileManager.default.removeItem(at: place)
            let how = NSWorkspace.OpenConfiguration()
            how.createsNewApplicationInstance = true; how.arguments = ["--links", place.path]; how.addsToRecentItems = false
            print("CHECK info: links go to \(NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com/")!)?.path ?? "nothing"), known copies \(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "sg.ricky.blank3").map(\.path))")
            do { _ = try await NSWorkspace.shared.open([URL(string: "https://example.com/?cold")!], withApplicationAt: Bundle.main.bundleURL, configuration: how) } catch { print("CHECK info: \(error)") }
            for _ in 0..<50 { if FileManager.default.fileExists(atPath: place.path) { break }; try? await Task.sleep(for: .milliseconds(500)) }
            let told = (try? String(contentsOf: place, encoding: .utf8)) ?? "BAD nothing came back"
            for line in told.split(separator: "\n") { say("link from another app", !line.hasPrefix("BAD") && !line.contains("not sent"), String(line)) }

            // Passwords, with a key that is thrown away and nothing written to the disk.
            let vault = Vault.shared
            let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
            do { _ = try Lock.make(asks: true); say("a key that wants Touch ID can be made", true) } catch { say("a key that wants Touch ID can be made", locked, locked ? "not tried, because this Mac is locked" : "\(error)") }
            vault.asks = false; vault.load()
            browser.openTab("https://example.com/"); try? await Task.sleep(for: .seconds(3))
            let form = "document.body.innerHTML = '<form onsubmit=\"return false\"><input name=email type=email><input id=p type=password><button>Go</button></form>'; 1"
            let values = "[...document.querySelectorAll('input')].map(one => one.value).join('|')"
            if let web = browser.page?.web {
                _ = await ask(web, form)
                let saved = vault.save([("example.com", "me@example.com", "first-Pass1"), ("other.org", "me", "other-Pass1")])
                let mine = vault.matches("https://www.example.com/x")
                say("passwords are saved locked", saved && mine.count == 1 && vault.file.logins.allSatisfy { !String(decoding: $0.sealed, as: UTF8.self).contains("Pass1") }, "\(vault.file.logins.count) saved, \(mine.count) for this site")
                say("only on their own site", vault.matches("https://example.com.evil.net/").isEmpty && vault.matches("http://example.com/").isEmpty && vault.matches("https://sub.example.com/").isEmpty)
                if let one = mine.first {
                    let done = await vault.fill(one), now = await ask(web, values)
                    say("filling in", done && now == "me@example.com|first-Pass1", now == "me@example.com|first-Pass1" ? "name and password arrive" : now)
                    var moved = one; moved.site = "other.org"
                    say("a changed file doesn't open", await vault.read(moved, "") == nil)
                }
                let wrong = (try? await web.callAsyncJavaScript("return blankLogin.fill('other.org', 'me', 'x')", arguments: [:], in: nil, contentWorld: Vault.world)) as? Bool
                let visible = await ask(web, "typeof window.blankLogin")
                say("the page can't ask for them", wrong == false && visible == "undefined")
                // Filled in by Blank: nothing to offer. Typed by you: an offer, once the form is gone.
                let submit = "document.querySelector('form').requestSubmit(); 1", gone = "document.body.innerHTML = 'Welcome'; 1"
                _ = await ask(web, submit); _ = await ask(web, gone); try? await Task.sleep(for: .seconds(2))
                let quiet = vault.offer == nil
                _ = await ask(web, form)
                _ = await ask(web, "document.querySelector('[type=email]').value = 'new@example.com'; document.querySelector('#p').value = 'typed-Pass2'; 1")
                _ = await ask(web, submit); let early = vault.offer == nil
                _ = await ask(web, gone); try? await Task.sleep(for: .seconds(2))
                say("offers to save what you typed", quiet && early && vault.offer == Vault.Offer(site: "example.com", user: "new@example.com", pass: "typed-Pass2", update: false), "quiet after filling \(quiet), waits for the page \(early), offer \(vault.offer != nil)")
                if let offer = vault.offer { await picture("offer.png", 900, 260, OfferCard(offer: offer).frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 45).padding(.trailing, 14)) }
                vault.acceptOffer(user: "new@example.com")
                _ = await ask(web, "document.body.innerHTML = '<form><input name=email type=email><input type=password autocomplete=new-password><input type=password autocomplete=new-password></form>'; document.querySelector('[type=email]').value = 'third@example.com'; 1")
                await vault.useStrong()
                let made = (await ask(web, values)).split(separator: "|").map(String.init)
                say("strong passwords", made.count == 3 && made[1] == made[2] && made[1].count == 20 && vault.matches("https://example.com/").contains { $0.user == "third@example.com" })
                await picture("passwords.png", 900, 560, VaultView())
                await picture("menu.png", 900, 300, LoginMenu(page: browser.page!, fresh: true).glass(corner: 18).padding(.top, 60))
            } else { say("passwords", false, "no page") }
            let read = Vault.entries("name,url,username,password,note\r\n\"A, B\",https://www.a.com/login,me,\"p\"\"w,1\",\r\nb,b.org,,x\r\n")
            say("importing", read.count == 2 && read[0].site == "a.com" && read[0].pass == "p\"w,1" && read[1].site == "b.org", "\(read.count) of 2")
            for tab in browser.tabs { browser.close(tab) }

            // Passkeys. The page plays the site: it makes one, signs in with it, and checks the signature itself.
            let may = [("example.com", "example.com"), ("example.com", "login.example.com")]
            let mayNot = [("com", "example.com"), ("com.sg", "a.com.sg"), ("github.io", "me.github.io"), ("ample.com", "example.com"), ("login.example.com", "example.com"), ("0.1", "10.0.0.1")]
            let wrong = may.filter { !Passkeys.fits($0.0, $0.1) } + mayNot.filter { Passkeys.fits($0.0, $0.1) }
            say("which sites may share passkeys", wrong.isEmpty, wrong.isEmpty ? "" : "\(wrong)")
            browser.openTab("https://example.com/"); try? await Task.sleep(for: .seconds(3))
            let site = """
            const own = window.navigator.credentials, same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]), raw = x => new Uint8Array(x), out = {};
            const hash = async x => raw(await crypto.subtle.digest('SHA-256', x)), told = x => JSON.parse(new TextDecoder().decode(x));
            const asked = crypto.getRandomValues(new Uint8Array(32)), user = crypto.getRandomValues(new Uint8Array(16));
            const options = (more = {}) => ({ publicKey: { challenge: asked, rp: { id: 'example.com', name: 'Example' }, user: { id: user, name: 'me@example.com', displayName: 'Me' }, pubKeyCredParams: [{ type: 'public-key', alg: -8 }, { type: 'public-key', alg: -7 }], ...more } });
            const fails = async (run, name) => { try { await run(); return 'went through' } catch (e) { return e.name === name ? true : String(e) } };
            out.able = await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
            const made = await own.create(options());
            out.real = made instanceof PublicKeyCredential && made.response instanceof AuthenticatorAttestationResponse && made.rawId.byteLength === 32 && made.toJSON().id === made.id;
            const first = told(made.response.clientDataJSON), auth = raw(made.response.getAuthenticatorData());
            out.made = first.type === 'webauthn.create' && first.origin === 'https://example.com' && first.challenge === btoa(String.fromCharCode(...asked)).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
            out.site = same(auth.slice(0, 32), await hash(new TextEncoder().encode('example.com'))) && auth[32] === 0x45 && same(auth.slice(55, 87), raw(made.rawId));
            const object = raw(made.response.attestationObject); out.object = object[0] === 0xa3 && object[object.length - auth.length - 1] === auth.length && same(object.slice(-auth.length), auth);
            const key = await crypto.subtle.importKey('spki', made.response.getPublicKey(), { name: 'ECDSA', namedCurve: 'P-256' }, true, ['verify']);
            const point = raw(await crypto.subtle.exportKey('raw', key)); out.point = same(auth.slice(97, 129), point.slice(1, 33)) && same(auth.slice(132, 164), point.slice(33));
            const got = await own.get({ publicKey: { challenge: asked, rpId: 'example.com', allowCredentials: [{ type: 'public-key', id: made.rawId }] } });
            const der = raw(got.response.signature), part = at => { const n = der[at + 1], x = der.slice(at + 2, at + 2 + n); return [at + 2 + n, new Uint8Array([...new Uint8Array(33), ...x]).slice(-32)] };
            const [next, r] = part(2), [, s] = part(next), signed = new Uint8Array([...raw(got.response.authenticatorData), ...await hash(got.response.clientDataJSON)]);
            out.signature = await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, new Uint8Array([...r, ...s]), signed);
            out.user = same(raw(got.response.userHandle), user) && got.id === made.id && told(got.response.clientDataJSON).type === 'webauthn.get';
            out.anyone = (await own.get({ publicKey: { challenge: asked } })).id === made.id;
            out.twice = await fails(() => own.create(options({ excludeCredentials: [{ type: 'public-key', id: made.rawId }] })), 'InvalidStateError');
            out.wrongSite = await fails(() => own.get({ publicKey: { challenge: asked, rpId: 'github.com' } }), 'SecurityError');
            out.wrongEnding = await fails(() => own.create(options({ rp: { id: 'com', name: 'x' } })), 'SecurityError');
            out.unknown = await fails(() => own.get({ publicKey: { challenge: asked, allowCredentials: [{ type: 'public-key', id: new Uint8Array(32) }] } }), 'NotAllowedError');
            out.givenUp = await fails(() => own.get({ publicKey: { challenge: asked }, signal: AbortSignal.abort() }), 'AbortError');
            return JSON.stringify(out);
            """
            if let web = browser.page?.web {
                var answer = "nothing"
                do { answer = try await web.callAsyncJavaScript(site, arguments: [:], in: nil, contentWorld: .page) as? String ?? "nothing" } catch { answer = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? "\(error)" }
                let results = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any] ?? [:]
                say("passkeys", results.count == 14 && results.values.allSatisfy { $0 as? Bool == true }, answer)
                say("passkeys are kept", vault.passkeys("example.com").count == 1 && vault.passkeys("example.com").first?.name == "me@example.com")
                // A page that loads ahead, or that isn't in front, gets nothing.
                browser.newTab()
                let behind = try? await web.callAsyncJavaScript("try { await navigator.credentials.get({ publicKey: { challenge: new Uint8Array(32) } }); return 'went through' } catch (e) { return e.name }", arguments: [:], in: nil, contentWorld: .page)
                say("passkeys only for the page in front", behind as? String == "NotAllowedError", "\(behind ?? "nothing")")
                _ = vault.save([("example.com", "me@example.com", "first-Pass1")])
                await picture("passwords.png", 900, 560, VaultView())
            }
            let old = try? JSONDecoder().decode(Vault.File.self, from: Data(#"{"logins":[{"id":"1","site":"a.com","user":"me","sealed":"AAAA","at":1}],"never":["b.com"]}"#.utf8))
            say("older password files still open", old?.logins.count == 1 && old?.passkeys == nil)
            for tab in browser.tabs { browser.close(tab) }

            // Two profiles must not know each other's cookies.
            @MainActor func cookie(_ script: String) async -> String { if let web = browser.page?.web { return await ask(web, script) }; return "no page" }
            browser.openTab("https://example.com/"); try? await Task.sleep(for: .seconds(3))
            let first = await cookie("document.cookie = 'who=main; path=/'; document.cookie")
            browser.change(to: .hidden)
            browser.openTab("https://example.com/"); try? await Task.sleep(for: .seconds(3))
            let second = await cookie("document.cookie")
            say("private keeps no passwords", !vault.usable && !vault.save([("example.com", "x", "y")]) && vault.file.logins.isEmpty)
            browser.change(to: .main); draw()
            say("profiles are apart", first.contains("who=main") && !second.contains("who=main") && browser.page?.url == "https://example.com/", "main has \(first), private has \(second.isEmpty ? "nothing" : second)")
            _ = await cookie("document.cookie = 'who=; path=/; max-age=0'")
            print(bad == 0 ? "CHECK all good" : "CHECK \(bad) problem(s)")
            exit(bad == 0 ? 0 : 1)
        }
        app.run()
    }
}

/// `Blank --links <file>`: a second Blank that macOS starts with a link, as if another app had opened one. It then sends itself
/// more links, with its window closed, tucked away and hidden, and writes down what became of them.
@MainActor enum LinkTest {
    nonisolated static let on = CommandLine.arguments.contains("--links")
    static var calls: [String] = []
    private static var lines: [String] = []
    private static var window: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true } }

    static func begin() {
        Task {
            try? await Task.sleep(for: .seconds(4)); note("cold")
            window?.close(); try? await Task.sleep(for: .seconds(1))
            await send("closed")
            await send("open")
            window?.miniaturize(nil); try? await Task.sleep(for: .seconds(1.5))
            await send("small")
            NSApp.hide(nil); try? await Task.sleep(for: .seconds(1))
            await send("hidden")
            // A web page that lies on this Mac.
            let page = FileManager.default.temporaryDirectory.appendingPathComponent("blank-check.html")
            try? "<title>From this Mac</title><p>hello".write(to: page, atomically: true, encoding: .utf8)
            Browser.shared.open(outside: [page]); try? await Task.sleep(for: .seconds(2))
            let shown = Browser.shared.page?.title ?? "none"
            lines.append("\(shown == "From this Mac" ? "ok" : "BAD") file: shows \(shown)")
            if let place = CommandLine.arguments.last { try? lines.joined(separator: "\n").write(toFile: place, atomically: true, encoding: .utf8) }
            exit(0)
        }
    }
    private static func send(_ name: String) async {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL), targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: "https://example.com/?\(name)"), forKeyword: AEKeyword(keyDirectObject))
        do { _ = try event.sendEvent(options: [.noReply], timeout: 5) } catch { lines.append("\(name): not sent, \(error)") }
        try? await Task.sleep(for: .seconds(2.5))
        note(name)
    }
    private static func note(_ name: String) {
        let browser = Browser.shared, link = "https://example.com/?\(name)"
        let good = browser.page?.url == link && window?.isVisible == true && window?.isMiniaturized == false && !NSApp.isHidden
        lines.append("\(good ? "ok" : "BAD") \(name): heard \(calls.contains(link)), page in front \(browser.page?.url ?? "none"), tabs \(browser.tabs.count), window \(window == nil ? "gone" : window?.isMiniaturized == true ? "tucked away" : window?.isVisible == true ? "there" : "closed")\(NSApp.isHidden ? ", hidden" : "")")
    }
}
