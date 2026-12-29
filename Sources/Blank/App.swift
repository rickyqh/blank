import AppKit
import SwiftUI

@main enum Start {
    @MainActor static func main() { if CommandLine.arguments.contains("--check") { Check.run() } else { BlankApp.main() } }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keys: Any?
    /// Another copy of Blank that already runs. Two at once would work on the same files, so this one hands over and quits.
    @MainActor private static let other: NSRunningApplication? = LinkTest.on ? nil : NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first {
        $0 != .current && $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleURL != nil && $0.bundleURL != Bundle.main.bundleURL && $0.bundleURL?.deletingLastPathComponent().lastPathComponent != "build"
    }
    /// If Blank is the default browser and there is a second copy of it somewhere, macOS may give the links to that one. This one is in use, so they belong here.
    @MainActor private static func claim() {
        Task {
            try? await Task.sleep(for: .seconds(20))
            guard let link = URL(string: "https://example.com/") else { return }
            if let now = NSWorkspace.shared.urlForApplication(toOpen: link), now != Bundle.main.bundleURL, Bundle(url: now)?.bundleIdentifier == Bundle.main.bundleIdentifier { LSRegisterURL(Bundle.main.bundleURL as CFURL, true) }
            NSLog("Links go to %@", NSWorkspace.shared.urlForApplication(toOpen: link)?.path ?? "nothing")
        }
    }
    @MainActor private static func hand(_ urls: [URL], to other: NSRunningApplication) {
        guard let place = other.bundleURL else { return }
        let how = NSWorkspace.OpenConfiguration()
        if urls.isEmpty { NSWorkspace.shared.openApplication(at: place, configuration: how) { _, _ in Task { @MainActor in NSApp.terminate(nil) } } }
        else { NSWorkspace.shared.open(urls, withApplicationAt: place, configuration: how) { _, _ in Task { @MainActor in NSApp.terminate(nil) } } }
    }
    func applicationDidFinishLaunching(_ note: Notification) {
        // A few keys that the menu can't have, because macOS uses them for windows.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in MainActor.assumeIsolated { Self.took(event) } ? nil : event }
        MainActor.assumeIsolated {
            if LinkTest.on { LinkTest.begin() }
            // Links come in right before this. Without one, only show the Blank that already runs.
            if let other = Self.other, LinkTest.calls.isEmpty { Self.hand([], to: other) } else if !LinkTest.on { Self.claim() }
        }
    }
    @MainActor private static func took(_ event: NSEvent) -> Bool {
        guard let window = NSApp.keyWindow, !PopupWindow.all.contains(where: { $0.window === window }), window.identifier?.rawValue.contains("main") == true else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control]), key = event.charactersIgnoringModifiers ?? "", browser = Browser.shared
        if flags == .command, key == "w" {
            if browser.tabs.count == 1, browser.page == nil { return false }
            browser.close(browser.active)
            return true
        }
        if flags == .command, let number = Int(key), (1...9).contains(number) { browser.activate(number: number); return true }
        if event.keyCode == 48, flags == .control { browser.step(1); return true }
        if event.keyCode == 48, flags == [.control, .shift] { browser.step(-1); return true }
        return false
    }
    func application(_ app: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            LinkTest.calls += urls.map(\.absoluteString)
            if let other = Self.other { Self.hand(urls, to: other) } else { Browser.shared.open(outside: urls) }
        }
    }
    func applicationWillTerminate(_ note: Notification) { MainActor.assumeIsolated { Store.flush() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
}

struct BlankApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var browser = Browser.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let _ = Browser.shared.openWindow = { openWindow(id: "main") }
        Window("Blank", id: "main") { BrowserView() }
            .defaultSize(width: 1280, height: 840)
            .windowStyle(.hiddenTitleBar)
            .commands { menus }
        MenuBarExtra("Blank", systemImage: "app.fill", isInserted: $browser.prefs.menuBar) { MenuBarView() }
            .menuBarExtraStyle(.window)
    }

    @CommandsBuilder private var menus: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { browser.showSettings = true }.keyboardShortcut(",")
            Button("Make Blank the Default Browser") { browser.makeDefault() }
            Button("Clear History and Site Data…") { browser.clearData() }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { browser.newTab() }.keyboardShortcut("t")
            Button("Search or Enter Address") { browser.editAddress() }.keyboardShortcut("l")
            Button("Reopen Closed Tab") { browser.reopen() }.keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            Button("Add or Remove Favourite") { browser.togglePin() }.keyboardShortcut("d")
        }
        CommandGroup(replacing: .printItem) {
            Button("Save as PDF…") { browser.savePDF() }.keyboardShortcut("s")
            Button("Print…") { browser.printPage() }.keyboardShortcut("p")
        }
        CommandGroup(after: .textEditing) { Button("Find in Page") { browser.startFind() }.keyboardShortcut("f") }
        CommandGroup(before: .toolbar) {
            Button("Reload") { browser.reload() }.keyboardShortcut("r")
            Button("Reload Without Cache") { browser.reload(hard: true) }.keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Allow or Block Ads on This Site") { browser.toggleAds() }
            Button("Pop Out Video") { browser.popOutVideo() }.keyboardShortcut("v", modifiers: [.command, .option])
            Button("Copy Link") { browser.copyLink() }.keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Button("Zoom In") { browser.zoom(1.1) }.keyboardShortcut("=")
            Button("Zoom Out") { browser.zoom(1 / 1.1) }.keyboardShortcut("-")
            Button("Actual Size") { browser.zoom(0) }.keyboardShortcut("0")
            Divider()
        }
        CommandMenu("Go") {
            Button("Back") { browser.move(-1) }.keyboardShortcut("[")
            Button("Forward") { browser.move(1) }.keyboardShortcut("]")
            Button("Home") { browser.home() }.keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            Button("All Tabs") { browser.toggleOverview() }.keyboardShortcut("\\", modifiers: [.command, .shift])
            Button("History") { withAnimation { browser.showHistory.toggle() } }.keyboardShortcut("y")
            Button("Next Tab") { browser.step(1) }
            Button("Previous Tab") { browser.step(-1) }
            Divider()
            Button("Gmail") { browser.openTab("https://mail.google.com/") }.keyboardShortcut("m", modifiers: [.command, .shift])
        }
        CommandMenu("Profiles") {
            ForEach(browser.profiles) { profile in Button(profile.name) { browser.change(to: profile) }.disabled(profile.id == browser.profile.id) }
            Divider()
            Button("New Profile…") { browser.showNewProfile = true }
            Button("Passwords…") { withAnimation { Vault.shared.showList = true } }.keyboardShortcut("p", modifiers: [.command, .option]).disabled(browser.profile.isPrivate)
            Button("Private") { browser.change(to: .hidden) }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(browser.profile.isPrivate)
        }
    }
}

/// The icon at the top of the screen: search from any app, and jump to a tab.
struct MenuBarView: View {
    @State private var browser = Browser.shared
    @State private var text = ""
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private func show(_ then: () -> Void) {
        openWindow(id: "main")
        NSApp.activate()
        browser.begin()
        then()
        dismiss()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search or type a website", text: $text).textFieldStyle(.plain).font(.system(size: 14))
                    .onSubmit {
                        guard let url = Address.resolve(text, browser.engine) else { return }
                        show { if browser.page == nil { browser.go(url) } else { browser.openTab(url) } }
                        text = ""
                    }
            }
            .padding(.horizontal, 12).frame(height: 34).glassEffect(.regular.interactive(), in: .capsule)
            ForEach(browser.tabs.filter { $0.page != nil }.prefix(8)) { tab in
                Button { show { browser.activate(tab) } } label: {
                    HStack(spacing: 8) {
                        SiteIcon(address: tab.page?.icon, name: tab.page?.title ?? "")
                        Text(tab.page?.title ?? "").lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Divider()
            HStack {
                Label("\(browser.prefs.blocked) blocked", systemImage: "shield.lefthalf.filled").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("New Tab") { show { browser.newTab() } }.buttonStyle(.glass)
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.glass)
            }
        }
        .padding(14).frame(width: 330).tint(Paint.accent(browser.prefs.hue))
    }
}
