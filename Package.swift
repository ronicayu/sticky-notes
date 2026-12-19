// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StickyNotes",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-markdown", from: "0.4.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1")
    ],
    targets: [
        // All app code lives here so the test target can import it. The
        // executable is only the NSApplication bootstrap.
        .target(
            name: "StickyNotesKit",
            dependencies: [
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/StickyNotesKit"
        ),
        .executableTarget(
            name: "StickyNotes",
            dependencies: ["StickyNotesKit"],
            path: "Sources/StickyNotes",
            linkerSettings: [
                // scripts/build-app.sh copies Sparkle.framework into
                // Contents/Frameworks, which is where the app looks for it.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "StickyNotesTests",
            dependencies: [
                "StickyNotesKit",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")
            ],
            path: "Tests/StickyNotesTests"
        )
    ]
)
