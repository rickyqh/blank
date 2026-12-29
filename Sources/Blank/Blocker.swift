import Foundation
import WebKit

/// The ad blocker. Safari's engine compiles the rules once, keeps the result, and then runs them by itself.
@MainActor final class Blocker {
    static let shared = Blocker()
    private(set) var lists: [WKContentRuleList] = []
    private(set) var problems: [String] = []
    private let names = ["ads", "companies"]

    static func text(_ name: String, _ kind: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: kind), let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }
    private lazy var link = WKUserScript(source: Self.text("page", "js"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: "blank"))
    private lazy var login = WKUserScript(source: Self.text("login", "js"), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .world(name: "blank"))
    /// Tells when the page first shows something. That is what you wait for. The last picture can come much later.
    private lazy var time = WKUserScript(source: """
    try { new PerformanceObserver((list, watcher) => { const first = list.getEntriesByName("first-contentful-paint")[0]; if (!first) return; watcher.disconnect();
      webkit.messageHandlers.blank.postMessage({ kind: "seen", url: "", at: performance.timeOrigin + first.startTime }); }).observe({ type: "paint", buffered: true }); } catch {}
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: "blank"))
    private lazy var passkey = WKUserScript(source: Self.text("passkey", "js"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    private lazy var youtube = WKUserScript(source: Self.text("youtube", "js"), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    func load() async {
        guard let store = WKContentRuleListStore.default() else { problems.append("no place for rules"); return }
        for name in names {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { problems.append("\(name).json is missing"); continue }
            // Fresh lists have another size, and so another name.
            let id = "blank-\(name)-\(size)"
            if let ready = await find(store, id) { lists.append(ready); continue }
            let text = (try? await Task.detached { try String(contentsOf: url, encoding: .utf8) }.value) ?? ""
            if let made = await compile(store, id, text) { lists.append(made) }
        }
    }
    private func find(_ store: WKContentRuleListStore, _ id: String) async -> WKContentRuleList? {
        await withCheckedContinuation { done in store.lookUpContentRuleList(forIdentifier: id) { list, _ in done.resume(returning: list) } }
    }
    private func compile(_ store: WKContentRuleListStore, _ id: String, _ text: String) async -> WKContentRuleList? {
        await withCheckedContinuation { done in
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: text) { list, error in
                if let error { print("Ad rules failed: \(error)") }
                done.resume(returning: list)
            }
        }
    }

    /// Gives a page its rules and scripts, or takes the blocking ones away on a site where you allow ads.
    func apply(to controller: WKUserContentController, blocking: Bool, links: Bool) {
        controller.removeAllContentRuleLists()
        controller.removeAllUserScripts()
        if links { controller.addUserScript(link) }
        controller.addUserScript(login)
        controller.addUserScript(time)
        controller.addUserScript(passkey)
        guard blocking else { return }
        controller.addUserScript(youtube)
        for list in lists { controller.add(list) }
    }
}
