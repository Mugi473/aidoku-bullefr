// swift-tools-version:5.9
// llama.cpp, préparé par moteur/llama.sh
import PackageDescription

let package = Package(
    name: "Llama",
    platforms: [.iOS(.v17)],
    products: [.library(name: "llama", targets: ["llama"])],
    targets: [.binaryTarget(name: "llama", path: "llama.xcframework")]
)
