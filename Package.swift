// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MailSift",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "MailCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "mailsift", dependencies: ["MailCore"]),
        .executableTarget(name: "MailSiftApp", dependencies: ["MailCore"]),
        .testTarget(name: "MailCoreTests", dependencies: ["MailCore"]),
    ],
    swiftLanguageModes: [.v5]
)
