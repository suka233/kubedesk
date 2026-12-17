// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "kd_texture",
    platforms: [.iOS(.v13)],
    products: [.library(name: "kd-texture", targets: ["kd_texture"])],
    dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
    targets: [.target(
        name: "kd_texture",
        dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")],
        publicHeadersPath: "include",
        linkerSettings: [.linkedFramework("CoreVideo"), .linkedFramework("CoreMedia"),
                         .linkedFramework("VideoToolbox"), .linkedFramework("UIKit")]
    )]
)
