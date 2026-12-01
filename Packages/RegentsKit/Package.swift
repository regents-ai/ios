// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RegentsKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "RegentsCore", targets: ["RegentsCore"]),
        .library(name: "RegentsPrivateCloud", targets: ["RegentsPrivateCloud"]),
        .library(name: "RegentsWallet", targets: ["RegentsWallet"]),
        .library(name: "RegentsInkling", targets: ["RegentsInkling"]),
        .library(name: "LookAtMyQuantInkling", targets: ["LookAtMyQuantInkling"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.32.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
        .package(url: "https://github.com/privy-io/privy-ios", from: "2.19.0"),
        .package(url: "https://github.com/coinbase/cdp-swift", from: "0.1.1"),
    ],
    targets: [
        .target(
            name: "LookAtMyQuantInkling",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        .target(
            name: "RegentsCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "RegentsPrivateCloud",
            dependencies: [
                "RegentsCore",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "RegentsWallet",
            dependencies: [
                "RegentsCore",
                "RegentsPrivateCloud",
                .product(name: "Privy", package: "privy-ios"),
                .product(name: "CDPCore", package: "cdp-swift"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "RegentsInkling",
            dependencies: [
                "RegentsCore",
                "LookAtMyQuantInkling",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "RegentsKitTests",
            dependencies: [
                "RegentsCore",
                "RegentsPrivateCloud",
                "RegentsInkling",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
