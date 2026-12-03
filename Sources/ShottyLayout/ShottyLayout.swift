//
//  ShottyLayout.swift
//  Commons
//

import SwiftUI

/// How Shotty sizes a preview's snapshot.
///
/// Its own product, so app code can mark previews without linking Shotty
/// (test code only). `Shotty` re-exports it.
public enum ShottyLayout: Sendable, Equatable {
	/// Natural size. Width is capped at the screen width, no safe areas.
	/// The default.
	case component
	/// A whole screen: forced to the screen size (`Shotty.screenSize`),
	/// with the device's safe areas.
	case screen
}

extension View {

	/// Tells Shotty how to snapshot this preview. Works anywhere in the
	/// view tree, so it can sit before `.preferredColorScheme` and friends.
	///
	///     #Preview { LoginView(viewModel: .mock).shottyLayout(.screen) }
	public func shottyLayout(_ layout: ShottyLayout) -> some View {
		preference(key: ShottyLayoutKey.self, value: layout)
	}
}

/// Read by Shotty; set it through `shottyLayout(_:)`.
public struct ShottyLayoutKey: PreferenceKey {
	public static let defaultValue = ShottyLayout.component

	public static func reduce(
		value: inout ShottyLayout,
		nextValue: () -> ShottyLayout
	) {
		// Any `.screen` in the tree wins.
		if nextValue() == .screen { value = .screen }
	}
}
