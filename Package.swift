// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Commons",
	platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(
            name: "Commons",
            targets: ["Commons"]
        ),
        // Separate so hosts link it into their test target only.
        .library(
            name: "Shotty",
            targets: ["Shotty"]
        ),
    ],
    targets: [
		.target(
			name: "Commons"
		),
		.target(
			name: "Shotty",
			dependencies: ["ShottyLayout"]
		),
		.target(
			name: "ShottyLayout"
		),
        .testTarget(
            name: "CommonsTests",
            dependencies: ["Commons"]
        ),
        .testTarget(
            name: "ShottyTests",
            dependencies: ["Shotty"]
        )
    ]
)
