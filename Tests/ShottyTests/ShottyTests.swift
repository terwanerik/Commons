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

	private struct Dot: View {
		let color: Color
		var body: some View {
			Color.white
				.frame(width: 20, height: 20)
				.overlay(alignment: .topLeading) {
					color.frame(width: 1, height: 1)
				}
		}
	}

	@Test func toleratesSmallChannelDifferences() async throws {
		let name = UUID().uuidString
		var reference: URL?
		let base = Box(
			color: Color(red: 100 / 255, green: 100 / 255, blue: 100 / 255)
		)
		let noisy = Box(
			color: Color(red: 102 / 255, green: 102 / 255, blue: 102 / 255)
		)

		do {
			try await Shotty.verify(base, name: name)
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

		try await Shotty.verify(
			noisy,
			name: name,
			accuracy: 1.0,
			pixelTolerance: 8
		)
		await #expect(throws: Shotty.VerificationError.self) {
			try await Shotty.verify(
				noisy,
				name: name,
				accuracy: 1.0,
				pixelTolerance: 0
			)
		}
	}

	@Test func failsOnLargeDifferenceDespiteTolerance() async throws {
		let name = UUID().uuidString
		var reference: URL?

		do {
			try await Shotty.verify(Dot(color: .white), name: name)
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

		await #expect(throws: Shotty.VerificationError.self) {
			try await Shotty.verify(
				Dot(
					color: Color(red: 55 / 255, green: 55 / 255, blue: 55 / 255)
				),
				name: name,
				accuracy: 1.0,
				pixelTolerance: 8
			)
		}
	}

	/// Animates endlessly unless Reduce Motion is on, like an equaliser.
	private struct Pulse: View {
		@Environment(\.accessibilityReduceMotion) private var reduceMotion
		@State private var big = false
		var body: some View {
			Color.red
				.frame(width: big ? 20 : 10, height: 10)
				.frame(width: 20, alignment: .leading)
				.animation(
					reduceMotion
						? nil
						: .easeInOut(duration: 0.6)
							.repeatForever(autoreverses: true),
					value: big
				)
				.onAppear { big = !reduceMotion }
		}
	}

	private struct PulseAtRest: View {
		var body: some View {
			Color.red
				.frame(width: 10, height: 10)
				.frame(width: 20, alignment: .leading)
		}
	}

	@Test func capturesWithReduceMotionSoEndlessAnimationsRest() async throws {
		let captures = [
			try await Shotty.capture(Pulse()),
			try await Shotty.capture(Pulse()),
		]
		let rest = try await Shotty.capture(PulseAtRest())
		#expect(captures.allSatisfy { $0 == rest })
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

	#if !canImport(UIKit)
	/// Stands in for an asset-catalog colour: resolves against the drawing
	/// appearance, not SwiftUI's environment.
	private struct AssetSwatch: View {
		var body: some View {
			Color(nsColor: NSColor(name: nil) {
				$0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
					? .black : .white
			})
			.frame(width: 20, height: 20)
		}
	}

	private struct SchemeSwatch: View {
		@Environment(\.colorScheme) private var colorScheme
		var body: some View {
			(colorScheme == .dark ? Color.red : Color.green)
				.frame(width: 20, height: 20)
		}
	}

	private func firstPixel(_ png: Data) throws -> (r: UInt8, g: UInt8, b: UInt8) {
		let bytes = try #require(Shotty.pixels(of: png)).bytes
		return (bytes[0], bytes[1], bytes[2])
	}

	/// Captures under a light and a dark app appearance, standing in for the
	/// Mac's system setting, and requires identical bytes.
	private func captureInBothAppearances<V: View>(_ view: V) async throws -> Data {
		let app = NSApplication.shared
		let previous = app.appearance
		defer { app.appearance = previous }
		app.appearance = NSAppearance(named: .aqua)
		let light = try await Shotty.capture(view)
		app.appearance = NSAppearance(named: .darkAqua)
		let dark = try await Shotty.capture(view)
		#expect(light == dark)
		return dark
	}

	@Test(arguments: [ColorScheme.light, .dark, nil])
	func coloursFollowThePreferredColorScheme(scheme: ColorScheme?) async throws {
		let asset = try firstPixel(
			try await captureInBothAppearances(
				AssetSwatch().preferredColorScheme(scheme)
			)
		)
		let swiftUI = try firstPixel(
			try await captureInBothAppearances(
				SchemeSwatch().preferredColorScheme(scheme)
			)
		)
		if scheme == .dark {
			#expect(asset == (0, 0, 0))
			#expect(swiftUI.r > swiftUI.g)
		} else {
			#expect(asset == (255, 255, 255))
			#expect(swiftUI.g > swiftUI.r)
		}
	}

	/// Draws nothing but a small mark, so the corners show the background.
	private struct NoBackground: View {
		var body: some View {
			Text("x").padding(40)
		}
	}

	private func windowBackground(
		_ name: NSAppearance.Name
	) throws -> [Int] {
		var color: NSColor?
		try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
			color = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)
		}
		let resolved = try #require(color)
		return [
			resolved.redComponent,
			resolved.greenComponent,
			resolved.blueComponent,
		].map { Int(($0 * 255).rounded()) }
	}

	@Test(arguments: [ColorScheme.light, .dark])
	func drawsOnTheWindowBackground(scheme: ColorScheme) async throws {
		let png = try await Shotty.capture(
			NoBackground().preferredColorScheme(scheme)
		)
		let image = try #require(Shotty.pixels(of: png))
		#expect(
			stride(from: 3, to: image.bytes.count, by: 4)
				.allSatisfy { image.bytes[$0] == 255 }
		)
		let expected = try windowBackground(
			scheme == .dark ? .darkAqua : .aqua
		)
		let corner = image.bytes[0..<3].map(Int.init)
		#expect(
			zip(corner, expected).allSatisfy { abs($0 - $1) <= 3 },
			"\(corner) is not \(expected)"
		)
	}

	@Test func aViewsOwnBackgroundCoversTheWindowBackground() async throws {
		let pixel = try firstPixel(
			try await Shotty.capture(Box(color: .red))
		)
		#expect(pixel.r > 200 && pixel.g < 100 && pixel.b < 100)
	}

	@Test func lightAndDarkCapturesDiffer() async throws {
		let light = try await Shotty.capture(
			AssetSwatch().preferredColorScheme(.light)
		)
		let dark = try await Shotty.capture(
			AssetSwatch().preferredColorScheme(.dark)
		)
		#expect(light != dark)
	}

	private func redRows(_ png: Data) throws -> (rows: ClosedRange<Int>, scale: Double, height: Int)? {
		let image = try #require(Shotty.pixels(of: png))
		var rows: [Int] = []
		var widest = 0
		for y in 0..<image.height {
			var count = 0
			for x in 0..<image.width {
				let i = (y * image.width + x) * 4
				let r = Int(image.bytes[i]), g = Int(image.bytes[i + 1]), b = Int(image.bytes[i + 2])
				if r > 180, r - g > 120, r - b > 120 {
					count += 1
				}
			}
			if count > 0 { rows.append(y) }
			widest = max(widest, count)
		}
		guard let first = rows.first, let last = rows.last else { return nil }
		return (first...last, Double(widest) / 30, image.height)
	}

	@Test func textDoesNotShiftOrCropTheCapture() async throws {
		let png = try await Shotty.capture(
			VStack(spacing: 0) {
				Text("Hello")
				Color.red.frame(width: 30, height: 10)
			}
			.padding(20)
		)
		let red = try #require(try redRows(png))
		// The bar sits just above the 20 pt bottom padding.
		let expectedLast = red.height - Int(20 * red.scale) - 1
		#expect(abs(red.rows.upperBound - expectedLast) <= 2)

		let textOnly = try await Shotty.capture(Text("Hello").padding(20))
		let image = try #require(Shotty.pixels(of: textOnly))
		let scale = image.height / 56 // 56 pt tall at the default text size
		let band = max(1, scale * 18)
		let background = Array(image.bytes[0..<4])
		for y in 0..<band {
			for x in 0..<image.width {
				let i = (y * image.width + x) * 4
				#expect(Array(image.bytes[i..<i + 4]) == background)
			}
		}
	}

	@Test func formWithControlsIsNotBlank() async throws {
		let png = try await Shotty.capture(
			VStack(alignment: .leading) {
				Text("Title")
				Text("Subtitle")
				Button("Action") {}
				Toggle("Option", isOn: .constant(true))
				Color.red.frame(width: 30, height: 10)
			}
			.padding(20)
		)
		#expect(try redRows(png) != nil)
		let image = try #require(Shotty.pixels(of: png))
		let first = Array(image.bytes[0..<4])
		let uniform = stride(from: 0, to: image.bytes.count, by: 4).allSatisfy {
			Array(image.bytes[$0..<$0 + 4]) == first
		}
		#expect(!uniform)
	}
	#endif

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
