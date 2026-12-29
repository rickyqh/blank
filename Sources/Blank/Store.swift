import AppKit
import SwiftUI

struct Pin: Codable, Hashable { var url: String; var title: String }
struct Visit: Codable { var count = 0; var origin = ""; var at: Double = 0; var icon: String? }
struct Seen: Codable { var title = ""; var count = 0; var at: Double = 0 }
struct SavedTab: Codable { var url: String?; var title: String? }
/// A profile has its own sign-ins, history, favourites, tabs and colour.
struct Profile: Codable, Identifiable, Hashable {
    var id: String, name: String, hue: Double
    static let main = Profile(id: "main", name: "Main", hue: 245)
    static let hidden = Profile(id: "private", name: "Private", hue: 300)
    var isPrivate: Bool { id == "private" }
}
struct SavedProfiles: Codable { var list = [Profile.main]; var current = "main" }
struct SavedSession: Codable { var active = 0; var tabs: [SavedTab] = [] }

/// What you chose in Settings. Anything that a file leaves out keeps its usual value.
struct Prefs: Codable, Equatable {
    var hue: Double = 245
    var scene = "hills"
    var engine = "google"
    var clock = true
    var showTime = true
    var suggest = true
    var preload = true
    var previews = true
    var menuBar = true
    var hideDock = false
    var pins: [Pin] = []
    var hidden: [String] = []
    var adsAllowed: [String] = []
    var blocked = 0

    init() {}
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func take<T: Decodable>(_ key: CodingKeys, _ usual: T) -> T { ((try? box.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? usual }
        hue = take(.hue, 245); scene = take(.scene, "hills"); engine = take(.engine, "google")
        clock = take(.clock, true); showTime = take(.showTime, true); suggest = take(.suggest, true)
        preload = take(.preload, true); previews = take(.previews, true); menuBar = take(.menuBar, true); hideDock = take(.hideDock, false)
        pins = take(.pins, []); hidden = take(.hidden, []); adsAllowed = take(.adsAllowed, []); blocked = take(.blocked, 0)
    }
}

struct SearchEngine: Identifiable {
    let id: String, name: String, address: String
    static let all = [
        SearchEngine(id: "google", name: "Google", address: "https://www.google.com/search?q="),
        SearchEngine(id: "duckduckgo", name: "DuckDuckGo", address: "https://duckduckgo.com/?q="),
        SearchEngine(id: "bing", name: "Bing", address: "https://www.bing.com/search?q=")
    ]
    static func named(_ id: String) -> SearchEngine { all.first { $0.id == id } ?? all[0] }
    func search(_ text: String) -> String {
        var fine = CharacterSet.alphanumerics; fine.insert(charactersIn: "-._~")
        return address + (text.addingPercentEncoding(withAllowedCharacters: fine) ?? "")
    }
}

/// Small files in ~/Library/Application Support/sg.ricky.blank3.
@MainActor enum Store {
    static let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    static let folder: URL = {
        let folder = base.appendingPathComponent("sg.ricky.blank3", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
    private static var waiting: [String: (task: Task<Void, Never>, write: @MainActor () -> Void)] = [:]
    /// Whose files these are. The main profile keeps its files at the top, where they always were.
    static var profile = Profile.main
    static func place(_ name: String) -> URL {
        if profile.id == "main" || name == "profiles.json" { return file(name) }
        let own = folder.appendingPathComponent("profiles/\(profile.id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        return own.appendingPathComponent(name)
    }
    static func forget(_ profile: Profile) { try? FileManager.default.removeItem(at: folder.appendingPathComponent("profiles/\(profile.id)")) }
    static let checking = CommandLine.arguments.contains("--check") || LinkTest.on

    static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    /// The first time, the settings, favourites and history of the older Blanks come along. They are only read.
    static func read<T: Decodable>(_ name: String, _ usual: T, older: Bool = true) -> T {
        if profile.isPrivate || LinkTest.on { return usual }
        let more = older && profile.id == "main" ? [base.appendingPathComponent("sg.ricky.blank2"), base.appendingPathComponent("Blank")] : []
        for file in [place(name)] + more.map({ $0.appendingPathComponent(name) }) {
            if let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        }
        return usual
    }
    static func save<T: Encodable>(_ name: String, _ value: @escaping @MainActor () -> T) {
        if checking || profile.isPrivate { return }
        waiting[name]?.task.cancel()
        let file = place(name)
        let write: @MainActor () -> Void = { waiting[name] = nil; if let data = try? JSONEncoder().encode(value()) { try? data.write(to: file, options: .atomic) } }
        waiting[name] = (Task { try? await Task.sleep(for: .milliseconds(700)); if !Task.isCancelled { write() } }, write)
    }
    /// Writes what is still waiting, before another profile takes over or Blank quits.
    static func flush() { for item in waiting.values { item.task.cancel(); item.write() } }

    /// Sites can leave keys of their own on this Mac, and the engine locks those with one more key. It would keep that one
    /// in the keychain, where only the very same build may read it, so macOS would ask for a password after every build.
    /// So it lives here, in a file that only you can read.
    static let siteKey: Data = {
        let place = file("site-key")
        if let key = try? Data(contentsOf: place), key.count == 16 { return key }
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        FileManager.default.createFile(atPath: place.path, contents: key, attributes: [.posixPermissions: 0o600])
        return key
    }()
}

/// The little pictures of sites.
@MainActor @Observable final class Icons {
    static let shared = Icons()
    private var pictures: [String: NSImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    func picture(_ address: String?) -> NSImage? {
        guard let address else { return nil }
        if let picture = pictures[address] { return picture }
        guard asked.insert(address).inserted, let url = URL(string: address) else { return nil }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let picture = NSImage(data: data), picture.isValid else { return }
            pictures[address] = picture
        }
        return nil
    }
}

/// One hue colours the whole browser, in light and in dark.
enum Paint {
    static func color(_ light: (Double, Double), _ dark: (Double, Double), _ hue: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { look in
            let (l, c) = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return oklch(l, c, hue)
        })
    }
    static func accent(_ hue: Double) -> Color { color((0.52, 0.14), (0.77, 0.12), hue) }
    static func sky(_ hue: Double) -> Color { color((0.955, 0.03), (0.235, 0.045), hue) }
    static func low(_ hue: Double) -> Color { color((0.90, 0.055), (0.17, 0.05), hue) }
    static func sun(_ hue: Double) -> Color { color((0.99, 0.02), (0.90, 0.035), hue + 150) }
    static func hill(_ row: Int, _ hue: Double) -> Color {
        let light = [(0.88, 0.06), (0.80, 0.08), (0.71, 0.10), (0.61, 0.11)], dark = [(0.30, 0.055), (0.26, 0.052), (0.215, 0.046), (0.17, 0.038)]
        return color(light[row], dark[row], hue)
    }
    static func oklch(_ l: Double, _ c: Double, _ h: Double) -> NSColor {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let x = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3), y = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3), z = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
        func gamma(_ v: Double) -> CGFloat { let v = min(1, max(0, v)); return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        return NSColor(srgbRed: gamma(4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z), green: gamma(-1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z),
                       blue: gamma(-0.0041960863 * x - 0.7034186147 * y + 1.7076147010 * z), alpha: 1)
    }
}
