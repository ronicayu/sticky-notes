// swift-tools-version:6.1
// KeyboardShortcuts 2.4.0 (sindresorhus/KeyboardShortcuts @ 1aef855) with one
// change: Utilities.swift loads strings from Bundle.keyboardShortcuts, which
// finds the resource bundle in the app's Contents/Resources.
import PackageDescription

let package = Package(
	name: "KeyboardShortcuts",
	defaultLocalization: "en",
	platforms: [
		.macOS(.v10_15)
	],
	products: [
		.library(
			name: "KeyboardShortcuts",
			targets: [
				"KeyboardShortcuts"
			]
		)
	],
	targets: [
		.target(
			name: "KeyboardShortcuts",
			swiftSettings: [
				.swiftLanguageMode(.v5)
			]
		)
	]
)
