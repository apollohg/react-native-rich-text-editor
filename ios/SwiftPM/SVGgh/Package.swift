// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SVGgh",
    platforms: [.iOS("16.4")],
    products: [.library(name: "SVGgh", targets: ["SVGgh"])],
    targets: [
        .target(
            name: "SVGgh",
            path: "Sources",
            exclude: ["LICENSE"],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("include/SVGgh")],
            linkerSettings: [.linkedLibrary("z")]
        )
    ]
)
