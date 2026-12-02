// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "liuying",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "liuying", targets: ["liuying"]),
        .executable(name: "liuyingctl", targets: ["liuyingctl"]),
        .executable(name: "LiuYingShareExtension", targets: ["LiuYingShareExtension"]),
        .library(name: "LiuYingCore", targets: ["LiuYingCore"]),
    ],
    targets: [
        .target(
            name: "LiuYingCore",
            path: "Sources/LiuYingCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "liuying",
            dependencies: ["LiuYingCore"],
            path: "Sources/liuying"
        ),
        .executableTarget(
            name: "liuyingctl",
            dependencies: ["LiuYingCore"],
            path: "Sources/liuyingctl"
        ),
        .executableTarget(
            name: "LiuYingShareExtension",
            dependencies: ["LiuYingCore"],
            path: "Sources/LiuYingShareExtension",
            // appex 必须以 Foundation 的 _NSExtensionMain 入口启动（Xcode 产品类型
            // com.apple.product-type.app-extension 会设 LD_ENTRY_POINT=_NSExtensionMain）。
            // SwiftPM 默认生成的 main 直接 return 0，进程拉起即退，宿主会报
            // Hub connection error 4097 / must have pid，分享菜单完全无反应。
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])
            ]
        ),
        .testTarget(
            name: "LiuYingCoreTests",
            dependencies: ["LiuYingCore"],
            path: "Tests/LiuYingCoreTests"
        ),
    ]
)