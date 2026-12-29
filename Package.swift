// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Blank",
    platforms: [.macOS(.v26)],
    targets: [.executableTarget(
        name: "Blank", path: "Sources/Blank",
        // Keeps the names of folders on the Mac that builds it out of the app.
        swiftSettings: [.unsafeFlags(["-gnone", "-file-prefix-map", "\(Context.packageDirectory)=."])],
        linkerSettings: [.unsafeFlags(["-Xlinker", "-S", "-Xlinker", "-x"])]
    )],
    swiftLanguageModes: [.v5]
)
