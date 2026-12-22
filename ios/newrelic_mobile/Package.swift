// swift-tools-version: 5.9
/*
 * Copyright (c) 2024-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import PackageDescription

// Flutter 3.41+ generates a sibling `FlutterFramework` package next to every
// plugin package and expects plugins to depend on it. Older Flutter versions
// don't generate it, and declaring a path dependency on a missing directory
// fails package resolution. Only declare the dependency when it exists so the
// plugin keeps working on older Flutter versions.
//
// Flutter links plugins into `.packages/<plugin>` as symlinks, and
// `Context.packageDirectory` keeps the symlink path, so the lexical parent
// directory is the one that holds `FlutterFramework`.
let flutterFrameworkURL = URL(fileURLWithPath: Context.packageDirectory)
    .deletingLastPathComponent()
    .appendingPathComponent("FlutterFramework")
let hasFlutterFramework = FileManager.default.fileExists(atPath: flutterFrameworkURL.path)

var packageDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/newrelic/newrelic-ios-agent-spm", exact: "7.7.11")
]
var targetDependencies: [Target.Dependency] = [
    .product(name: "NewRelic", package: "newrelic-ios-agent-spm")
]

if hasFlutterFramework {
    packageDependencies.append(.package(name: "FlutterFramework", path: "../FlutterFramework"))
    targetDependencies.append(.product(name: "FlutterFramework", package: "FlutterFramework"))
}

let package = Package(
    name: "newrelic_mobile",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "newrelic-mobile", targets: ["newrelic_mobile"])
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "newrelic_mobile",
            dependencies: targetDependencies
        )
    ]
)
