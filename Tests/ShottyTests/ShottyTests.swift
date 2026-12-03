import ImageIO
import SwiftUI
import Testing
@testable import Shotty

@MainActor
@Suite(.serialized)
struct ShottyTests {

	private struct Box: View {
		let color: Color
		var body: some View {
			color.frame(width: 20, height: 20)
		}
	}

	private struct Box_Previews: PreviewProvider {
		static var previews: some View {
			Box(color: .red).previewDisplayName("Red")
		}
	}

	@Test func recordsThenMatchesThenFailsOnDiff() async throws {
		let name = UUID().uuidString
		var reference: URL?

		// 1. No reference: records and fails.
		do {
			try await Shotty.verify(Box(color: .red), name: name)
			Issue.record("expected noReferenceFile")
		} catch Shotty.VerificationError.noReferenceFile(let path) {
			reference = path
		}
		defer {
			if let reference {
				do {
					try FileManager.default.removeItem(at: reference)
				} catch {
					Issue.record(error)
				}
			}
		}

		// 2. Same view: passes.
		try await Shotty.verify(Box(color: .red), name: name)

		// 3. Different view: fails.
		await #expect(throws: Shotty.VerificationError.self) {
			try await Shotty.verify(Box(color: .blue), name: name)
		}
	}

	@Test func capturesPreviewProviders() async throws {
		do {
			try await Shotty.verifyPreviews(of: [Box_Previews.self])
		} catch Shotty.VerificationError.multiple {
			// First run records the reference image; remove it again.
			try removeSnapshots()
		}
	}

	private func removeSnapshots() throws {
		try FileManager.default.removeItem(
			at: URL(fileURLWithPath: #filePath)
				.deletingLastPathComponent()
				.appendingPathComponent("__Snapshots__")
		)
	}

	/// An app's own marker, as apps declare it without linking Shotty.
	private enum ShottyLayout { case component, screen }

	private struct AppMarker: ViewModifier {
		let layout: ShottyLayout
		func body(content: Content) -> some View { content }
	}

	@Test func readsAnAppsOwnLayoutMarker() {
		let screen = Text("x").modifier(AppMarker(layout: .screen))
		let component = Text("x").modifier(AppMarker(layout: .component))
		#expect(Shotty.declaredLayout(in: screen) == .screen)
		#expect(Shotty.declaredLayout(in: component) == .component)
	}

	@Test func readsDeclaredLayoutFromTheViewType() {
		let screen = Text("x").padding().shottyLayout(.screen).opacity(1)
		#expect(Shotty.declaredLayout(in: screen) == .screen)
		#expect(Shotty.declaredLayout(in: Text("x").padding()) == nil)
	}

	@Test func waitsForTwoMatchingFrames() async throws {
		var frames = [Data([1]), Data([2]), Data([2]), Data([3])]
		let settled = try await Shotty.settledFrame { frames.removeFirst() }
		#expect(settled == Data([2]))
		#expect(frames == [Data([3])])
	}

	@Test func layoutSizesSnapshots() async throws {
		func pixelSize(_ data: Data) throws -> CGSize {
			let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
			let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
			return CGSize(width: image.width, height: image.height)
		}
		let component = try await Shotty.capture(Box(color: .red))
		#expect(try pixelSize(component) == CGSize(width: 40, height: 40))

		let screen = try await Shotty.capture(
			Box(color: .red).shottyLayout(.screen)
		)
		#expect(
			try pixelSize(screen)
				== CGSize(width: 1600, height: 1200) // 800 x 600 @2x
		)
	}

	@Test func filtersPreviewsByFile() async throws {
		#expect(Shotty.previewFiles(inModule: "ShottyTests") == ["ShottyTests"])
		// A file without previews is reported, not silently skipped.
		do {
			try await Shotty.verifyPreviews(
				inModule: "ShottyTests",
				files: ["NoSuchFile"]
			)
			Issue.record("expected a missing-file failure")
		} catch Shotty.VerificationError.multiple(let failures) {
			#expect(failures == ["No #Preview in NoSuchFile.swift (module ShottyTests)"])
		}
	}

	@Test func capturesMacroPreviews() async throws {
		let found = PreviewDiscovery.previews(inModule: "ShottyTests")
		#expect(found.unsupported.isEmpty)
		#expect(found.found.map(\.displayName) == ["MacroRed"])

		do {
			try await Shotty.verifyPreviews(inModule: "ShottyTests")
		} catch Shotty.VerificationError.multiple {
			try removeSnapshots()
		}
	}
}

#Preview("MacroRed") { Color.red.frame(width: 20, height: 20) }
