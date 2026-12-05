// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "CCJobs",
  platforms: [.macOS(.v14)],
  targets: [
    .executableTarget(name: "CCJobs", path: "Sources/CCJobs")
  ]
)
