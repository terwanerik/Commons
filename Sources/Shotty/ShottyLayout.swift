//
//  ShottyLayout.swift
//  Commons
//

import SwiftUI

@_exported import ShottyLayout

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
