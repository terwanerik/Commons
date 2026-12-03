//
//  PreviewDiscovery.swift
//  Commons
//

import DeveloperToolsSupport
import Foundation
import MachO
import SwiftUI

/// Finds `#Preview` macros at runtime and extracts their views.
///
/// SwiftUI has no public API for this, so it relies on runtime internals:
/// - `#Preview` expands to a type conforming to `PreviewRegistry`. We find
///   those by scanning every image's `__swift5_types` section.
/// - `Preview` hides its body. We reach the `makeBody` closure through
///   `Mirror` and call it as `() -> any View`, which matches the layout of
///   SwiftUI's `ViewPreviewBody` (checked at runtime, see `bodyMaker`).
///
/// Test code only. Nothing here may ship in an app.
@MainActor
enum PreviewDiscovery {

	struct Found {
		let fileID: String
		let line: Int
		let displayName: String?
		let view: any View
	}

	enum DiscoveryError: Error, LocalizedError {
		case unsupportedPreview(fileID: String, line: Int, reason: String)

		var errorDescription: String? {
			switch self {
			case .unsupportedPreview(let fileID, let line, let reason):
				"Unsupported #Preview at \(fileID):\(line): \(reason)"
			}
		}
	}

	/// Every `#Preview` whose `fileID` starts with `"<module>/"`.
	/// Previews that can't be extracted (e.g. UIKit ones) are returned in
	/// `unsupported`.
	static func previews(
		inModule module: String
	) -> (found: [Found], unsupported: [DiscoveryError]) {
		var found: [Found] = []
		var unsupported: [DiscoveryError] = []
		for registry in registries() where registry.fileID.hasPrefix(module + "/") {
			do {
				let preview = try registry.makePreview()
				found.append(
					Found(
						fileID: registry.fileID,
						line: registry.line,
						displayName: displayName(of: preview),
						view: try body(of: preview)
					)
				)
			} catch let error as DiscoveryError {
				unsupported.append(error)
			} catch {
				unsupported.append(
					.unsupportedPreview(
						fileID: registry.fileID,
						line: registry.line,
						reason: error.localizedDescription
					)
				)
			}
		}
		return (found.sorted { ($0.fileID, $0.line) < ($1.fileID, $1.line) }, unsupported)
	}

	// MARK: - Registry discovery

	private static func registries() -> [any PreviewRegistry.Type] {
		var result: [any PreviewRegistry.Type] = []
		for index in 0..<_dyld_image_count() {
			guard let header = _dyld_get_image_header(index) else { continue }
			var size: UInt = 0
			guard
				let section = getsectiondata(
					UnsafeRawPointer(header)
						.assumingMemoryBound(to: mach_header_64.self),
					"__TEXT",
					"__swift5_types",
					&size
				)
			else { continue }

			for record in 0..<Int(size) / 4 {
				guard let type = registryType(
					recordAt: UnsafeRawPointer(section) + record * 4
				) else { continue }
				result.append(type)
			}
		}
		return result
	}

	/// Reads a type descriptor. Only calls the metadata accessor when the
	/// name looks like a `#Preview` registry, so system types are never touched.
	private static func registryType(
		recordAt record: UnsafeRawPointer
	) -> (any PreviewRegistry.Type)? {
		var target = record + Int(record.loadUnaligned(as: Int32.self) & ~1)
		if record.loadUnaligned(as: Int32.self) & 1 == 1 {
			// Indirect: the record points at a pointer to the descriptor.
			target = target.loadUnaligned(as: UnsafeRawPointer.self)
		}
		let flags = target.loadUnaligned(as: UInt32.self)
		let isGeneric = flags & 0x80 != 0
		let nameField = target + 8
		let name = nameField + Int(nameField.loadUnaligned(as: Int32.self))
		guard
			!isGeneric,
			String(cString: name.assumingMemoryBound(to: CChar.self))
				.contains("PreviewRegistry")
		else { return nil }

		let accessorField = target + 12
		let accessor = accessorField
			+ Int(accessorField.loadUnaligned(as: Int32.self))
		typealias Accessor = @convention(c) (Int) -> UnsafeRawPointer?
		guard let metadata = unsafeBitCast(accessor, to: Accessor.self)(0)
		else { return nil }
		return unsafeBitCast(metadata, to: Any.Type.self)
			as? any PreviewRegistry.Type
	}

	// MARK: - Preview internals

	private static func displayName(of preview: Preview) -> String? {
		child(of: preview, "displayName") as? String
	}

	private static func child(of value: Any, _ label: String) -> Any? {
		Mirror(reflecting: value).children
			.first { $0.label == label }?.value
	}

	private static func body(of preview: Preview) throws -> any View {
		// preview.dataSource.preview.structure.singlePreview.makeBody
		var value: Any? = child(of: preview, "dataSource")
		for step in ["preview", "structure"] {
			value = value.flatMap { child(of: $0, step) }
		}
		// Enum payloads: `singlePreview` is a case, its payload a labeled tuple.
		value = value.flatMap { Mirror(reflecting: $0).children.first }
			.flatMap { $0.label == "singlePreview" ? $0.value : nil }
		guard var maker = value.flatMap({ child(of: $0, "makeBody") })
		else {
			throw DiscoveryError.unsupportedPreview(
				fileID: "?",
				line: 0,
				reason: "not a single SwiftUI preview"
			)
		}
		return try call(&maker)
	}

	/// Calls SwiftUI's `@MainActor () -> ViewPreviewBody` as `() -> any View`.
	private static func call(_ maker: inout Any) throws -> any View {
		let expected = "ViewPreviewBody"
		guard
			"\(type(of: maker))".hasSuffix("-> \(expected)"),
			MemoryLayout<any View>.size == 40
		else {
			throw DiscoveryError.unsupportedPreview(
				fileID: "?",
				line: 0,
				reason: "unexpected body type \(type(of: maker))"
			)
		}
		// A function value is (code pointer, context); `Any` stores it inline.
		let words = withUnsafeBytes(of: &maker) {
			$0.loadUnaligned(as: (UInt, UInt).self)
		}
		let make = unsafeBitCast(words, to: (@MainActor () -> any View).self)
		return make()
	}
}
