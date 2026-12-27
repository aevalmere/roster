// swift-tools-version:5.10
import PackageDescription
let package = Package(
    name: "Roster", platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.21.0")],
    targets: [.executableTarget(name: "Roster", dependencies: ["SwiftTerm"])])
