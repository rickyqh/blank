import SwiftUI

/// The whole window: the page fills all of it, and one slim row of glass floats over its top edge.
struct BrowserView: View {
    @State private var browser = Browser.shared
    @State private var near = false
    @State private var vault = Vault.shared
    @State private var leaving: Task<Void, Never>?

    private var barShows: Bool { !browser.prefs.hideDock || near || browser.page == nil || browser.showShield || browser.showSettings || browser.showNewProfile || vault.showMenu || !browser.suggestions.isEmpty }
    private func hover(_ now: Bool) {
        leaving?.cancel()
        if now { near = true } else { leaving = Task { try? await Task.sleep(for: .milliseconds(450)); if !Task.isCancelled { near = false } } }
    }
    var body: some View {
        ZStack(alignment: .top) {
            PageHost(front: browser.page?.error == nil ? browser.page : nil, preview: browser.preview?.page, card: browser.preview?.shown == true ? browser.card : nil,
                     all: browser.tabs.flatMap(\.stack).compactMap(\.web) + [browser.preview?.page.web].compactMap { $0 }, inset: browser.inset)
            if browser.page == nil { HomeView() }
            if let error = browser.page?.error { ErrorView(why: error) }
            CardHead()
            if browser.finding { FindBar().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, browser.barHeight + 10).padding(.trailing, 14) }
            if browser.showOverview { OverviewView().transition(.opacity) }
            SpotCard()
            if let offer = vault.offer { OfferCard(offer: offer).id(offer.site + offer.user).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, browser.barHeight + 10).padding(.trailing, 14).transition(.move(edge: .top).combined(with: .opacity)) }
            if vault.showList { VaultView().transition(.scale(scale: 0.96).combined(with: .opacity)) }
            if browser.showHistory { HistoryView().transition(.scale(scale: 0.96).combined(with: .opacity)) }
            NoteView().frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 18)
            if barShows { TopBar().onHover(perform: hover).transition(.move(edge: .top).combined(with: .opacity)) }
            else { Color.clear.frame(height: 10).contentShape(.rect).onHover(perform: hover) }
        }
        .animation(.smooth(duration: 0.22), value: barShows)
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 420)
        .tint(Paint.accent(browser.prefs.hue))
        .background(WindowButtons(show: barShows))
        .onAppear { browser.begin() }
    }
}
/// Finds out where macOS put the window buttons, so that the bar lines up with them, and hides them along with it.
struct WindowButtons: NSViewRepresentable {
    let show: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let show = show
        DispatchQueue.main.async {
            guard let window = view.window, let close = window.standardWindowButton(.closeButton) else { return }
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(kind)?.isHidden = !show }
            let middle = window.frame.height - close.convert(close.bounds, to: nil).midY
            if middle > 8, middle < 40, abs(Browser.shared.barMiddle - middle) > 0.5 { Browser.shared.barMiddle = middle }
        }
    }
}

/* ---------- the bar ---------- */
/// The tabs keep their place on the left. The address sits on the right and grows into the empty space between, so the tabs never move under the mouse.
struct TopBar: View {
    @State private var browser = Browser.shared
    @State private var vault = Vault.shared
    /// The key shows up where it can do something.
    private var hasKey: Bool { vault.usable && browser.page.map { ($0.hasLogin && $0.url.hasPrefix("https")) || !vault.matches($0.url).isEmpty } == true }
    @State private var typing = false
    @State private var over = false
    @State private var shrinking: Task<Void, Never>?
    /// While you close tabs, the others keep their size until the mouse leaves. The next ✕ is then right under it.
    @State private var frozen: CGFloat?

    private struct Sizes { var small = false, tight = false, address: CGFloat = 0, tab: CGFloat = 34, shown = 1 }
    private func sizes(_ window: CGFloat) -> Sizes {
        var it = Sizes()
        let page = browser.page != nil, count = CGFloat(browser.tabs.count)
        it.small = window < 960
        it.tight = typing && window < 1150      // The buttons step aside while you type. The tabs never do.
        let rest: CGFloat = it.small ? 140 : 180, wide = min(420, window * 0.3)
        var others: CGFloat = 84 + 8 + 41 + 10 + (it.small ? 41 : 110)
        if page && browser.prefs.showTime && !it.small { others += 89 }
        if hasKey && !it.tight { others += 30 }
        if !it.tight { others += page ? (it.small ? 71 : 101) + 101 : 71 + 41 }
        // Room for the address to grow is kept free from the start.
        let kept = !page ? 0 : typing ? min(520, window * 0.42) : it.small ? rest : wide
        let room = max(74, window - others - kept - (page ? 11 : 0))
        it.tab = min(frozen ?? 150, 150, max(34, (room + 3) / count - 3))
        let fit = max(2, Int((room + 3) / (it.tab + 3)))
        it.shown = browser.tabs.count <= fit ? browser.tabs.count : fit - 1
        let free = window - others - 11 - CGFloat(it.shown) * (it.tab + 3)
        it.address = !page ? 0 : typing ? kept : over ? max(rest, min(wide, free)) : rest
        return it
    }
    /// The tabs that fit, always with the one you are on.
    private func shown(_ count: Int) -> ArraySlice<Tab> {
        let at = browser.tabs.firstIndex { $0 === browser.active } ?? 0
        let first = max(0, min(at - count / 2, browser.tabs.count - count))
        return browser.tabs[first..<min(browser.tabs.count, first + count)]
    }
    private func hover(_ now: Bool) {
        shrinking?.cancel()
        if now { over = true } else {
            // A moment of patience, so that it doesn't jump when the mouse only slips off its edge.
            shrinking = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { over = false } }
        }
    }

    var body: some View {
        GeometryReader { area in row(sizes(area.size.width)) }
            .frame(height: 32)
            .padding(.top, max(1, browser.barMiddle - 16))
            .animation(.smooth(duration: 0.22), value: typing).animation(.smooth(duration: 0.22), value: over).animation(.smooth(duration: 0.22), value: frozen)
            .onChange(of: browser.active.id) { typing = false; over = false }
            .onChange(of: browser.tabs.count) { old, new in if new > old || new < 2 { frozen = nil } }
    }
    private func row(_ it: Sizes) -> some View {
        HStack(spacing: 7) {
            if let page = browser.page, browser.prefs.showTime, !it.small { SpeedLabel(page: page) }
            if !it.tight {
                HStack(spacing: 0) {
                    BarButton("Back (⌘[)", "arrow.left", off: !browser.canBack) { browser.move(-1) }
                    BarButton("Forward (⌘])", "arrow.right", off: !browser.canForward) { browser.move(1) }
                    if browser.page != nil && !it.small { BarButton("Home (⌘⇧H)", "house") { browser.home() } }
                }
                .modifier(BarGlass())
            }
            HStack(spacing: 3) {
                if browser.tabs.count > 1 {
                    ForEach(shown(it.shown)) { tab in
                        TabChip(tab: tab, on: tab === browser.active, width: it.tab) { frozen = it.tab; browser.close(tab) }.transition(.opacity)
                    }
                    if browser.tabs.count > it.shown {
                        Button("+\(browser.tabs.count - it.shown)") { browser.showOverview = true }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).frame(width: 34, height: 28).contentShape(.capsule).help("Show all tabs (⌘⇧\\)")
                    }
                }
                BarButton("New tab (⌘T)", "plus") { browser.newTab() }
            }
            .modifier(BarGlass()).onHover { if !$0 { frozen = nil } }
            Color.clear.frame(maxWidth: .infinity).contentShape(.rect).gesture(WindowDragGesture()).onTapGesture(count: 2) { NSApp.keyWindow?.performZoom(nil) }
            if let page = browser.page {
                AddressPill(page: page, wide: over, typing: $typing).frame(width: it.address).modifier(BarGlass(tint: true))
                    .contentShape(.capsule).onHover(perform: hover)
                    .overlay(alignment: .topTrailing) { if !browser.suggestions.isEmpty { SuggestionList().frame(width: 520).offset(y: 38) } }
                    .zIndex(2)
            }
            if !it.tight {
                HStack(spacing: 0) {
                    if let page = browser.page {
                        if hasKey {
                            BarButton("Passwords for this site", "key.fill") { vault.showMenu.toggle() }
                                .popover(isPresented: $vault.showMenu, arrowEdge: .bottom) { LoginMenu(page: page, fresh: page.fresh) }
                        }
                        BarButton("Ad blocking on this site", browser.blocks(page.url) ? "shield.lefthalf.filled" : "shield.slash") { browser.showShield.toggle() }
                            .popover(isPresented: $browser.showShield, arrowEdge: .bottom) { ShieldView(page: page) }
                        BarButton("Add to favourites (⌘D)", browser.pinned ? "star.fill" : "star") { browser.togglePin() }
                    }
                    MoreButton().popover(isPresented: $browser.showSettings, arrowEdge: .bottom) { SettingsView() }
                }
                .modifier(BarGlass())
            }
            ProfileButton(small: it.small)
        }
        .frame(height: 32)
        .padding(.leading, 84).padding(.trailing, 8)
        .background { Color.clear.contentShape(.rect).gesture(WindowDragGesture()) }
    }
}
/// Glass, or a flat colour in the pictures that the check draws, because glass comes out empty there.
extension View {
    @ViewBuilder func glass(_ kind: Glass = .regular) -> some View {
        if Browser.shared.flat { background(Color.gray.opacity(0.35), in: .capsule) } else { glassEffect(kind, in: .capsule) }
    }
    @ViewBuilder func glass(corner: CGFloat) -> some View {
        if Browser.shared.flat { background(Color(white: 0.27), in: .rect(cornerRadius: corner)) } else { glassEffect(.regular, in: .rect(cornerRadius: corner)) }
    }
}
/// How long this page took. Green is quick, orange is slow.
struct SpeedLabel: View {
    let page: Page
    private var colour: Color {
        guard let ms = page.wait else { return .secondary }
        return ms < 1000 ? .green : ms < 3000 ? .yellow : .orange
    }
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundStyle(colour)
            TimeLabel(page: page)
        }
        .padding(.horizontal, 10).frame(width: 82, height: 32).glass()
        .help(page.wait.map { "You saw it after \($0) ms" + (page.ms.map { all in all == 0 ? "" : ". Everything was loaded after \(all) ms" } ?? "") } ?? "Loading")
    }
}
struct ProfileButton: View {
    var small = false
    @State private var browser = Browser.shared
    var body: some View {
        Menu {
            ForEach(browser.profiles) { profile in
                Button { browser.change(to: profile) } label: { if profile.id == browser.profile.id { Label(profile.name, systemImage: "checkmark") } else { Text(profile.name) } }
            }
            Divider()
            if !browser.profile.isPrivate { Button("Passwords…") { withAnimation { Vault.shared.showList = true } } }
            Button("New Profile…") { browser.showNewProfile = true }
            Button(browser.profile.isPrivate ? "Leave Private" : "Private") { browser.change(to: browser.profile.isPrivate ? browser.profiles[0] : .hidden) }
        } label: {
            HStack(spacing: 6) {
                if browser.profile.isPrivate { Image(systemName: "eyeglasses").font(.system(size: 11)) } else { Circle().fill(Paint.accent(browser.prefs.hue)).frame(width: 12, height: 12) }
                if !small { Text(browser.profile.name).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: 74) }
            }
            .padding(.horizontal, 11).frame(height: 32).contentShape(.capsule)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .glass(.regular.interactive())
        .help("Profiles")
        .popover(isPresented: $browser.showNewProfile, arrowEdge: .bottom) { NewProfileView() }
    }
}
struct NewProfileView: View {
    @State private var name = ""
    @State private var hue = 150.0
    private var ready: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    private func add() { guard ready else { return }; Browser.shared.showNewProfile = false; Browser.shared.addProfile(name, hue) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New profile").font(.headline)
            Text("It has its own sign-ins, passwords, history, favourites and tabs.").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("Name, such as School", text: $name).textFieldStyle(.roundedBorder).onSubmit(add)
            HuePicker(hue: $hue)
            HStack { Spacer(); Button("Create", action: add).buttonStyle(.glassProminent).disabled(!ready) }
        }
        .padding(18).frame(width: 290)
    }
}
struct HuePicker: View {
    @Binding var hue: Double
    private let colours: [(String, Double)] = [("Red", 22), ("Orange", 62), ("Green", 150), ("Teal", 195), ("Blue", 245), ("Purple", 300), ("Pink", 350)]
    var body: some View {
        HStack(spacing: 10) {
            ForEach(colours, id: \.0) { name, value in
                Button { withAnimation { hue = value } } label: {
                    Circle().fill(Paint.accent(value)).frame(width: 26, height: 26).overlay { if hue == value { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) } }
                }
                .buttonStyle(.plain).accessibilityLabel(name)
            }
        }
    }
}

struct BarGlass: ViewModifier {
    var tint = false
    @State private var browser = Browser.shared
    func body(content: Content) -> some View {
        content.padding(2).frame(height: 32).glass(tint ? .regular.tint(Paint.accent(browser.prefs.hue).opacity(0.18)) : .regular)
    }
}
struct BarButton: View {
    let name: String, picture: String, off: Bool, action: () -> Void
    @State private var over = false
    init(_ name: String, _ picture: String, off: Bool = false, action: @escaping () -> Void) { self.name = name; self.picture = picture; self.off = off; self.action = action }
    var body: some View {
        Button(action: action) {
            Image(systemName: picture).font(.system(size: 12, weight: .semibold)).frame(width: 30, height: 28)
                .background(over && !off ? Color.primary.opacity(0.1) : .clear, in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain).disabled(off).opacity(off ? 0.35 : 1).onHover { over = $0 }.help(name).accessibilityLabel(name)
    }
}
struct MoreButton: View {
    @State private var browser = Browser.shared
    var body: some View {
        Menu {
            Button("All Tabs") { browser.toggleOverview() }
            Button("History") { withAnimation { browser.showHistory = true } }
            Divider()
            if browser.page != nil {
                Button("Find in Page") { browser.startFind() }
                Button("Pop Out Video") { browser.popOutVideo() }
                Button("Copy Link") { browser.copyLink() }
                Button("Save as PDF…") { browser.savePDF() }
                Button("Print…") { browser.printPage() }
                Divider()
            }
            Button("Settings…") { browser.showSettings = true }
        } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 30, height: 28).contentShape(.capsule) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("More")
    }
}
struct AddressPill: View {
    let page: Page, wide: Bool
    @Binding var typing: Bool
    @State private var browser = Browser.shared
    var body: some View {
        HStack(spacing: 8) {
            if typing { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
            else { Image(systemName: page.url.hasPrefix("https") ? "lock.fill" : "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(.secondary) }
            AddressField(resting: wide ? Address.plain(page.url) : Address.short(page.url), full: page.url, hint: "Search or type a website", size: 13, centered: true, focus: browser.focusAddress,
                         mayFocus: { [page] in Browser.shared.page === page }) { typing = $0 }
            if !typing {
                Button(page.loading ? "Stop" : "Reload", systemImage: page.loading ? "xmark" : "arrow.clockwise") { if page.loading { page.web?.stopLoading() } else { browser.reload() } }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).frame(height: 28)
        .background(alignment: .leading) {
            // The bar itself fills up while a page loads.
            GeometryReader { area in
                Capsule().fill(.tint.opacity(0.28)).frame(width: max(28, area.size.width * page.progress)).opacity(page.loading ? 1 : 0)
                    .animation(.smooth(duration: 0.3), value: page.progress).animation(.smooth, value: page.loading)
            }
            .allowsHitTesting(false)
        }
    }
}
/// A tab: its site's picture and its name, or only the picture when there are many.
struct TabChip: View {
    let tab: Tab, on: Bool, width: CGFloat, close: () -> Void
    @State private var over = false
    private var title: String { tab.page.map { $0.title.isEmpty ? Address.short($0.url) : $0.title } ?? "New tab" }
    private var named: Bool { width >= 72 }
    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                // Under the mouse the picture turns into the close button. It keeps its place, so nothing jumps.
                if over && (named || on) {
                    Button("Close \(title)", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 9, weight: .heavy)).frame(width: 18, height: 18).background(Color.primary.opacity(0.12), in: .circle).contentShape(.circle)
                } else if let page = tab.page { if page.loading { ProgressView().controlSize(.mini) } else { SiteIcon(address: page.icon, name: page.title, size: 16) } }
                else { Image(systemName: "house").font(.system(size: 11, weight: .semibold)) }
            }
            .frame(width: 18, height: 18)
            if named { Text(title).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(.horizontal, named ? 8 : 0).frame(width: width, height: 28)
        .background(on ? Paint.accent(Browser.shared.prefs.hue).opacity(0.28) : Color.primary.opacity(over ? 0.09 : 0), in: .capsule)
        .contentShape(.capsule)
        .onTapGesture { Browser.shared.activate(tab) }
        .onHover { over = $0 }
        .help(title)
        .contextMenu {
            Button("Close Tab") { Browser.shared.close(tab) }
            Button("Close Other Tabs") { for other in Browser.shared.tabs where other !== tab { Browser.shared.close(other) } }
        }
        .accessibilityElement(children: .combine).accessibilityLabel(title).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/* ---------- all tabs, history ---------- */
struct OverviewView: View {
    @State private var browser = Browser.shared
    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 18) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 320), spacing: 22)], spacing: 22) {
                    ForEach(browser.tabs) { tab in
                        VStack(spacing: 8) {
                            ZStack {
                                Rectangle().fill(Paint.sky(browser.prefs.hue))
                                if let page = tab.page, let picture = browser.pictures[page.id] { Image(nsImage: picture).resizable().scaledToFill() }
                                else { Image(systemName: tab.page == nil ? "house" : "globe").font(.system(size: 34)).foregroundStyle(.secondary) }
                            }
                            .frame(height: 170).clipShape(.rect(cornerRadius: 14))
                            HStack(spacing: 7) {
                                if let page = tab.page { SiteIcon(address: page.icon, name: page.title, size: 14) }
                                Text(tab.page?.title ?? "New tab").lineLimit(1)
                                Spacer(minLength: 0)
                                Button("Close", systemImage: "xmark") { browser.close(tab) }.labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                            }
                            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 6)
                        }
                        .padding(8)
                        .glassEffect(tab === browser.active ? .regular.tint(Paint.accent(browser.prefs.hue).opacity(0.35)).interactive() : .regular.interactive(), in: .rect(cornerRadius: 20))
                        .onTapGesture { browser.activate(tab); withAnimation { browser.showOverview = false } }
                    }
                }
            }
            .padding(.horizontal, 40).padding(.top, 60).padding(.bottom, 40)
        }
        .background(.ultraThinMaterial)
        .contentShape(.rect).onTapGesture { withAnimation { browser.showOverview = false } }
        .onExitCommand { withAnimation { browser.showOverview = false } }
    }
}
struct HistoryView: View {
    @State private var browser = Browser.shared
    @State private var text = ""
    @FocusState private var focused: Bool
    private func leave() { withAnimation { browser.showHistory = false } }
    var body: some View {
        ZStack {
            Color.black.opacity(0.12).contentShape(.rect).onTapGesture(perform: leave)
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                    TextField("Search history", text: $text).textFieldStyle(.plain).focused($focused).onExitCommand(perform: leave)
                    Button("Clear…") { leave(); browser.clearData() }.buttonStyle(.glass)
                }
                .font(.system(size: 15))
                let found = browser.history(text)
                if found.isEmpty { Text(text.isEmpty ? "Pages you visit show up here" : "Nothing found").foregroundStyle(.secondary).frame(maxHeight: .infinity) }
                else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(found) { one in
                                HStack(spacing: 10) {
                                    SiteIcon(address: one.icon, name: one.title)
                                    VStack(alignment: .leading, spacing: 1) { Text(one.title).lineLimit(1); Text(Address.short(one.url)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                                    Spacer(minLength: 8)
                                    Text(one.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10).frame(height: 42).contentShape(.rect)
                                .onTapGesture { leave(); if browser.page == nil { browser.go(one.url) } else { browser.openTab(one.url) } }
                            }
                        }
                    }
                }
            }
            .padding(18).frame(width: 560, height: 480).glassEffect(.regular, in: .rect(cornerRadius: 26))
        }
        .onAppear { focused = true }
    }
}

/* ---------- floating things ---------- */
struct SuggestionList: View {
    @State private var browser = Browser.shared
    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(browser.suggestions.enumerated()), id: \.element.id) { index, one in
                HStack(spacing: 10) {
                    if one.search { Image(systemName: "magnifyingglass").frame(width: 16).foregroundStyle(.secondary) } else { SiteIcon(address: one.icon, name: one.title) }
                    Text(one.title).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(one.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.system(size: 13)).padding(.horizontal, 12).frame(height: 34)
                .background(index == browser.chosen ? Paint.accent(browser.prefs.hue).opacity(0.22) : Color.clear, in: .rect(cornerRadius: 12))
                .contentShape(.rect)
                .onTapGesture { browser.go(one.url) }
                .onHover { if $0 { browser.ahead(one.url, after: 120) } }
            }
        }
        .padding(6)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}
struct FindBar: View {
    @State private var browser = Browser.shared
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in page", text: $browser.findText).textFieldStyle(.plain).frame(width: 180).focused($focused)
                .onSubmit { browser.find(); focused = true }
                .onChange(of: browser.findText) { browser.find() }
                .onExitCommand { browser.endFind() }
            if browser.findMissing { Text("Not found").font(.system(size: 11)).foregroundStyle(.secondary) }
            Button("Previous", systemImage: "chevron.up") { browser.find(back: true) }
            Button("Next", systemImage: "chevron.down") { browser.find() }
            Button("Close", systemImage: "xmark") { browser.endFind() }
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).padding(.horizontal, 14).frame(height: 36)
        .glassEffect(.regular, in: .capsule)
        .onChange(of: browser.focusFind, initial: true) { focused = true }
    }
}
/// Above the little window: which site it is, and how far along.
struct CardHead: View {
    @State private var browser = Browser.shared
    var body: some View {
        if let preview = browser.preview, preview.shown, let card = browser.card {
            HStack(spacing: 8) {
                if preview.page.loading { ProgressView().controlSize(.mini) } else { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                Text(Address.short(preview.url)).lineLimit(1)
                Spacer(minLength: 0)
                TimeLabel(page: preview.page)
            }
            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 14).frame(width: card.width, height: 32)
            .glassEffect(.regular, in: .capsule)
            .position(x: card.midX, y: card.minY - 21)
            .allowsHitTesting(false).transition(.opacity)
        }
    }
}
struct NoteView: View {
    @State private var browser = Browser.shared
    var body: some View {
        if let note = browser.note {
            HStack(spacing: 12) {
                Text(note).lineLimit(1)
                if let file = browser.noteFile { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.buttonStyle(.plain).foregroundStyle(.tint) }
            }
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 18).frame(height: 38)
            .glassEffect(.regular, in: .capsule)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
struct ErrorView: View {
    let why: String
    @State private var browser = Browser.shared
    var body: some View {
        VStack(spacing: 12) {
            Text("This page didn't open").font(.system(size: 24, weight: .semibold))
            Text(why).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("Try Again") { browser.reload() }.buttonStyle(.glassProminent).controlSize(.large).padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Scenery(kind: "plain", hue: browser.prefs.hue, photo: nil))
    }
}

/// How long the page took, counting along while it loads.
struct TimeLabel: View {
    let page: Page
    @State private var browser = Browser.shared
    var body: some View {
        if browser.prefs.showTime {
            Group {
                if let ms = page.wait { Text(ms == 0 ? "instant" : "\(ms) ms") }
                else if page.loading { TimelineView(.periodic(from: .now, by: 0.1)) { now in Text("\(max(0, Int(now.date.timeIntervalSince(page.started) * 1000))) ms") } }
            }
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
        }
    }
}

struct SiteIcon: View {
    let address: String?, name: String
    var size: CGFloat = 16
    @State private var browser = Browser.shared
    var body: some View {
        if let picture = Icons.shared.picture(address) { Image(nsImage: picture).resizable().scaledToFit().frame(width: size, height: size).clipShape(.rect(cornerRadius: size / 4)) }
        else {
            Text(name.first.map { String($0).uppercased() } ?? "?").font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Paint.accent(browser.prefs.hue), in: .rect(cornerRadius: size / 4))
        }
    }
}

/* ---------- home ---------- */
struct Scenery: View {
    let kind: String, hue: Double, photo: NSImage?
    var body: some View {
        if kind == "photo", let photo { Color.clear.overlay { Image(nsImage: photo).resizable().scaledToFill() }.clipped() }
        else {
            LinearGradient(colors: [Paint.sky(hue), Paint.low(hue)], startPoint: .top, endPoint: .bottom)
                .overlay { if kind != "plain" { Hills(hue: hue) } }
        }
    }
}
/// Rolling hills in the browser's own colour.
struct Hills: View {
    let hue: Double
    private let rows: [(y: Double, a: Double, b: Double, w: Double)] = [(0.640, 260, 46, 0.4), (0.725, 210, 40, 2.6), (0.805, 300, 38, 4.4), (0.885, 240, 30, 0.9)]
    var body: some View {
        Canvas { canvas, size in
            let scale = size.height / 1000
            canvas.fill(Path(ellipseIn: CGRect(x: size.width * 0.84 - 84 * scale, y: 246 * scale, width: 168 * scale, height: 168 * scale)), with: .color(Paint.sun(hue)))
            for (index, row) in rows.enumerated() {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: 0.0, through: size.width + 16, by: 16) {
                    let far = x / scale
                    path.addLine(to: CGPoint(x: x, y: (row.y * 1000 + sin(far / row.a + row.w) * row.b + sin(far / (row.a * 0.43) + row.w * 2.3) * row.b * 0.35) * scale))
                }
                path.addLine(to: CGPoint(x: size.width + 16, y: size.height))
                path.closeSubpath()
                canvas.fill(path, with: .color(Paint.hill(index, hue)))
            }
        }
    }
}
struct HomeView: View {
    @State private var browser = Browser.shared
    @Namespace private var glass
    var body: some View {
        VStack(spacing: 26) {
            if browser.prefs.clock {
                TimelineView(.everyMinute) { now in
                    Text(now.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute()).font(.system(size: 76, weight: .thin, design: .rounded)).monospacedDigit()
                }
            }
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                AddressField(resting: "", full: "", hint: "Search or type a website", size: 17, focus: browser.focusAddress, mayFocus: { Browser.shared.page == nil })
            }
            .padding(.horizontal, 20).frame(width: 560, height: 54)
            .glassEffect(.regular.interactive(), in: .capsule)
            .overlay(alignment: .top) { if !browser.suggestions.isEmpty { SuggestionList().frame(width: 560).offset(y: 64) } }
            .zIndex(1)
            GlassEffectContainer(spacing: 14) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(92), spacing: 14), count: max(1, min(6, browser.tiles.count))), spacing: 16) {
                    ForEach(browser.tiles, id: \.url) { TileView(tile: $0) }
                }
                .fixedSize()
            }
            if browser.prefs.blocked > 0 { Text("\(browser.prefs.blocked) ads and trackers blocked so far").font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Scenery(kind: browser.prefs.scene, hue: browser.prefs.hue, photo: browser.photo))
        .contentShape(.rect)
        .onTapGesture { browser.endTyping(); NSApp.keyWindow?.makeFirstResponder(nil) }
        .onAppear { browser.editAddress() }
        .onChange(of: browser.active.id) { browser.editAddress() }
    }
}
struct TileView: View {
    let tile: Pin
    @State private var browser = Browser.shared
    @State private var over = false
    var body: some View {
        VStack(spacing: 8) {
            SiteIcon(address: browser.icon(tile.url), name: tile.title, size: 32).frame(width: 66, height: 66)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
                .overlay(alignment: .topTrailing) {
                    if over {
                        Button("Remove \(tile.title)", systemImage: "xmark.circle.fill") { browser.drop(tile) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).offset(x: 6, y: -6)
                    }
                }
            Text(tile.title).font(.system(size: 12)).lineLimit(1)
        }
        .frame(width: 92).contentShape(.rect)
        .onTapGesture { if NSEvent.modifierFlags.contains(.command) { browser.openTab(tile.url, behind: true) } else { browser.go(tile.url) } }
        .onHover { over = $0; if $0 { browser.warm(tile.url) } }
        .help(tile.url)
        .accessibilityAddTraits(.isButton)
    }
}

/* ---------- settings ---------- */
struct ShieldView: View {
    let page: Page
    @State private var browser = Browser.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(page.blocked)").font(.system(size: 34, weight: .semibold, design: .rounded)).contentTransition(.numericText())
                Text("blocked on this page").foregroundStyle(.secondary)
            }
            Toggle("Block ads on \(Address.short(page.url))", isOn: Binding(get: { browser.blocks(page.url) }, set: { _ in browser.toggleAds() })).toggleStyle(.switch)
                .disabled(Address.isSignIn(page.url))
            Text("\(browser.prefs.blocked) in total").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(18).frame(width: 290, alignment: .leading)
    }
}
struct SettingsView: View {
    @State private var browser = Browser.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Colour").font(.headline)
            HuePicker(hue: $browser.prefs.hue)
            Text("Home background").font(.headline)
            HStack(spacing: 8) {
                ForEach([("hills", "Hills"), ("plain", "Plain"), ("photo", "Your photo…")], id: \.0) { id, name in
                    if browser.prefs.scene == id { Button(name) { if id == "photo" { browser.pickPhoto() } }.buttonStyle(.glassProminent) }
                    else { Button(name) { if id == "photo" { browser.pickPhoto() } else { withAnimation { browser.prefs.scene = id } } }.buttonStyle(.glass) }
                }
            }
            Divider()
            Picker("Search with", selection: $browser.prefs.engine) { ForEach(SearchEngine.all) { Text($0.name).tag($0.id) } }
            Toggle("Search suggestions while typing", isOn: $browser.prefs.suggest)
            Toggle("Load pages before you click", isOn: $browser.prefs.preload)
            Toggle("Show the page while you hover", isOn: $browser.prefs.previews).disabled(!browser.prefs.preload)
            Toggle("Show load time", isOn: $browser.prefs.showTime)
            Toggle("Clock on the home page", isOn: $browser.prefs.clock)
            Toggle("Icon in the menu bar", isOn: $browser.prefs.menuBar)
            Toggle("Hide the bar until I move up there", isOn: $browser.prefs.hideDock)
            if browser.profile.id != "main", !browser.profile.isPrivate { Button("Delete the profile \(browser.profile.name)…", role: .destructive) { browser.removeProfile() }.buttonStyle(.glass) }
        }
        .toggleStyle(.switch).controlSize(.small).padding(20).frame(width: 340, alignment: .leading)
    }
}
