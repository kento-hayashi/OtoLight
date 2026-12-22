// swift-tools-version: 5.9
import PackageDescription

let link: [CXXSetting] = [
    .headerSearchPath("../../Vendor/link/include"), .headerSearchPath("../../Vendor/asio/include"),
    .define("LINK_PLATFORM_UNIX", to: "1"), .define("LINK_PLATFORM_MACOSX", to: "1"),
    .define("ASIO_STANDALONE", to: "1"), .define("ASIO_NO_TYPEID", to: "1"),
]

let package = Package(
    name: "OtoLight",
    platforms: [.macOS("14.2")],
    dependencies: [
        // アプリの自動更新
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
    ],
    targets: [
        .target(name: "CLink", cxxSettings: link + [.define("OTOLIGHT_LISTEN_ONLY")]),
        // djayの代わりをする、改造していないLinkの相手（テスト用）
        .executableTarget(name: "FakeDJ", cxxSettings: link),
        .target(name: "OtoLightCore", dependencies: ["CLink"]),
        .executableTarget(
            name: "OtoLight",
            dependencies: ["OtoLightCore", .product(name: "Sparkle", package: "Sparkle")],
            // Sparkleは OtoLight.app/Contents/Frameworks に入れる
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "OtoLightTests", dependencies: ["OtoLightCore", "OtoLight", "FakeDJ"]),
    ],
    cxxLanguageStandard: .cxx17
)
