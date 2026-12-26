// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "react-native-rich-text-editor-code-highlighting",
    platforms: [.iOS("16.4")],
    products: [
        .library(name: "NativeEditorCodeHighlighting", targets: ["NativeEditorCodeHighlighting"])
    ],
    dependencies: [
        .package(path: "../../ExpoModulesCoreHeaders"),
        .package(path: "../react-native-rich-text-editor")
    ],
    targets: [
        .binaryTarget(name: "NativeEditorHighlighting", path: "ios/NativeEditorHighlighting.xcframework"),
        .systemLibrary(name: "native_editor_highlightingFFI", path: "ios/native_editor_highlightingFFI"),
        .target(
            name: "NativeEditorCodeHighlighting",
            dependencies: [
                .product(name: "ExpoModulesCoreHeaders", package: "ExpoModulesCoreHeaders"),
                .product(name: "ReactNativeProseEditor", package: "react-native-rich-text-editor"),
                "NativeEditorHighlighting", "native_editor_highlightingFFI"
            ],
            path: "ios",
            exclude: ["NativeEditorHighlighting.xcframework", "native_editor_highlightingFFI"]
        )
    ],
    swiftLanguageModes: [.v5]
)
