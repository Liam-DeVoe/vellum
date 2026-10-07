// swift-tools-version: 5.9
import PackageDescription

// vellum's editor engine. See vellum's CLAUDE.md for the
// architecture and the performance rule that governs everything in here.
let package = Package(
    name: "VellumCore",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "VellumCore", targets: ["VellumCore"])
    ],
    targets: [
        // Tools version 5.9 keeps the target in the Swift 5 language mode, matching
        // both apps.
        .target(name: "VellumCore")
    ]
)
