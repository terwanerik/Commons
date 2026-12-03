//
//  ShottyLayout.swift
//  Commons
//

import SwiftUI

/// How Shotty sizes a preview's snapshot.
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

struct ShottyLayoutKey: PreferenceKey {
	static let defaultValue = ShottyLayout.component

	static func reduce(value: inout ShottyLayout, nextValue: () -> ShottyLayout) {
		// Any `.screen` in the tree wins.
		if nextValue() == .screen { value = .screen }
	}
}

/// Receives the layout preference. Written on the main thread only.
final class ShottyLayoutBox: @unchecked Sendable {
	var layout = ShottyLayout.component
}

extension View {

	/// iOS 26 softens scroll content under an imaginary bar. A component
	/// snapshot has no bars, so the blur would just hide its top.
	@ViewBuilder
	func shottyHidingScrollEdgeEffects() -> some View {
		if #available(iOS 26, macOS 26, *) {
			scrollEdgeEffectHidden(true, for: .all)
		} else {
			self
		}
	}
}
