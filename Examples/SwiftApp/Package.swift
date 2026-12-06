// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "SwiftApp",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "SwiftApp", targets: ["SwiftApp"])
  ],
  dependencies: [
    .package(path: "../..")
  ],
  targets: [
    .executableTarget(
      name: "SwiftApp",
      dependencies: [.product(name: "BarrelKit", package: "sdk-swift")],
      exclude: ["Resources/Info.plist"],
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-sectcreate",
          "-Xlinker", "__TEXT",
          "-Xlinker", "__info_plist",
          "-Xlinker", "Sources/SwiftApp/Resources/Info.plist",
        ])
      ]
    )
  ]
)
