// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "kd_bridge",
    platforms: [.iOS(.v13)],
    products: [.library(name: "kd-bridge", targets: ["kd_bridge"])],
    dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
    targets: [.target(
        name: "kd_bridge",
        dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")]
    )]
)
