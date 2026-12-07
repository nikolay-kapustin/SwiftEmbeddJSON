// swift-tools-version: 6.2
// EmbeddedJSON: a heap-free JSON pull parser for Embedded Swift.
// Embedded settings (-enable-experimental-feature Embedded, -wmo, triple) are NOT set here:
// they live in Scripts/ and in the Swift SDK, so the library stays a regular SwiftPM dependency.
import PackageDescription

let coreSettings: [SwiftSetting] = [
    .enableExperimentalFeature("Lifetimes"),   // @_lifetime for the ~Escapable scanner
]

let package = Package(
    name: "EmbeddedJSON",
    products: [
        .library(name: "EmbeddedJSON", targets: ["EmbeddedJSON"]),
        .executable(name: "json-probe", targets: ["json-probe"]),
    ],
    targets: [
        .target(name: "EmbeddedJSON", swiftSettings: coreSettings),
        .executableTarget(
            name: "json-probe",
            dependencies: ["EmbeddedJSON"],
            swiftSettings: coreSettings + [.enableExperimentalFeature("Extern")]   // @_extern(c) putchar
        ),
        .testTarget(
            name: "EmbeddedJSONTests",
            dependencies: ["EmbeddedJSON"],
            swiftSettings: coreSettings
        ),
    ]
)
