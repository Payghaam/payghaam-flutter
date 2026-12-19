// swift-tools-version: 5.9

import Foundation
import PackageDescription

let package = Package(
    name: "payghaam_flutter",
    platforms: [
        // Must match Payghaam's minimum (payghaam-ios's Package.swift: .iOS(.v15))
        // — SPM enforces this transitively as a hard build error, unlike
        // CocoaPods which only warns on a mismatched s.platform.
        .iOS("15.0"),
    ],
    products: [
        .library(name: "payghaam-flutter", targets: ["payghaam_flutter"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        // Canonical native SDK, resolved from its own repo by git tag (not a
        // local path — payghaam-ios and payghaam-flutter are separate repos).
        // The only iOS distribution since 0.2.6: CocoaPods Trunk went read-only
        // on 2 December 2026, and the `Payghaam` pod stops at 0.1.8.
        // clearBridgeIdentity(anonymousId:) and batched registration require 0.1.9+;
        // in-app messages (bridgeStartInAppSession, trackScreen) require 0.2.0+.
        .package(url: "https://github.com/payghaam/payghaam-ios.git", from: "0.2.0"),
    ],
    targets: [
        .target(
            name: "payghaam_flutter",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "Payghaam", package: "payghaam-ios"),
            ]
        ),
    ]
)
