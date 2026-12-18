//
//  Shotty.swift
//  Commons
//
//  Created by Erik Terwan on 03/12/2026.
//

import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Snapshot testing for SwiftUI views and previews.
///
/// Reference images are stored next to the calling test file, in
/// `__Snapshots__/<TestFile>/<Platform>/<test>.<name>.png`, so they live in the host repo.
@MainActor
public enum Shotty {

	public static var forceRecord: Bool = false

	/// Fixed so references are identical across machines and simulators.
	private static let scale: CGFloat = 2

	public enum VerificationError: Error, LocalizedError {
		case couldNotCapture
		case noWindowScene
		case noReferenceFile(path: URL)
		case diffFailure(reference: URL, new: URL)
		case multiple([String])

		public var errorDescription: String? {
			switch self {
			case .couldNotCapture:
				"Could not render the view to an image."
			case .noWindowScene:
				"No UIWindowScene. Run the tests hosted in the app."
			case .noReferenceFile(let path):
				"No reference image. Recorded a new one at \(path.path); "
					+ "review it and run again."
			case .diffFailure(let reference, let new):
				"Snapshot differs. Reference: \(reference.path) "
					+ "New: \(new.path)"
			case .multiple(let failures):
				"\(failures.count) preview(s) failed:\n"
					+ failures.joined(separator: "\n")
			}
		}
	}

	/// Verifies every `#Preview` declared in `module` (the first path
	/// component of `#fileID`, usually the target name).
	///
	/// `files` limits it to the previews in those source files, by name
	/// without extension (`["TBButton"]`), so one screen or component can
	/// be checked on its own; a listed file without previews fails.
	/// Reference names don't depend on `files`, so pass the same
	/// `testName` from every per-file test to share one set of images.
	///
	/// `pixelTolerance` ignores per-channel differences up to that value
	/// (rendering noise); with `accuracy: 1.0` any larger change fails.
	///
	/// iOS snapshots follow each preview's `.preferredColorScheme(_:)` and
	/// are light without one, whatever the simulator's appearance.
	///
	/// macOS snapshots follow each preview's `.preferredColorScheme(_:)` and
	/// are light without one, whatever the Mac's appearance. Like iOS, they
	/// are drawn on the window background of that colour scheme.
	///
	/// Uses SwiftUI internals (see `PreviewDiscovery`); test code only.
	/// Runs all previews, then throws one error listing every failure.
	public static func verifyPreviews(
		inModule module: String,
		files: Set<String>? = nil,
		accuracy: Double = 0.99,
		pixelTolerance: UInt8 = 0,
		fileID: StaticString = #fileID,
		file filePath: StaticString = #filePath,
		testName: String = #function
	) async throws {
		let all = PreviewDiscovery.previews(inModule: module)
		let wanted = { (previewFileID: String) in
			files.map { $0.contains(sourceName(previewFileID)) } ?? true
		}
		let found = all.found.filter { wanted($0.fileID) }
		let unsupported = all.unsupported.filter { error in
			guard case .unsupportedPreview(let previewFileID, _, _) = error
			else { return true }
			return wanted(previewFileID)
		}
		let missing = (files ?? []).subtracting(found.map { sourceName($0.fileID) })
			.sorted()
			.map { "No #Preview in \($0).swift (module \(module))" }
		var items = found.map { preview in
			(
				name: "\(sourceName(preview.fileID)).\(preview.displayName ?? "line\(preview.line)")",
				view: AnyView(preview.view)
			)
		}
		// Same displayName twice in one file would share a reference image.
		var seen = Set<String>()
		for index in items.indices where !seen.insert(items[index].name).inserted {
			items[index].name += ".\(found[index].line)"
		}
		try await verifyAll(
			items,
			extraFailures: missing + unsupported.map(\.localizedDescription),
			accuracy: accuracy,
			pixelTolerance: pixelTolerance,
			fileID: fileID,
			file: filePath,
			testName: testName
		)
	}

	/// The source files in `module` that declare a `#Preview`, by name
	/// without extension, sorted. For checking that every screen and
	/// component has its own snapshot test.
	public static func previewFiles(inModule module: String) -> [String] {
		let (found, unsupported) = PreviewDiscovery.previews(inModule: module)
		var names = Set(found.map { sourceName($0.fileID) })
		for case .unsupportedPreview(let fileID, _, _) in unsupported {
			names.insert(sourceName(fileID))
		}
		return names.sorted()
	}

	/// `"TabBook/TBButton.swift"` → `"TBButton"`.
	private static func sourceName(_ fileID: String) -> String {
		URL(fileURLWithPath: fileID).deletingPathExtension().lastPathComponent
	}

	/// Verifies every preview of the given `PreviewProvider` types.
	public static func verifyPreviews(
		of providers: [any _PreviewProvider.Type],
		accuracy: Double = 0.99,
		pixelTolerance: UInt8 = 0,
		fileID: StaticString = #fileID,
		file filePath: StaticString = #filePath,
		testName: String = #function
	) async throws {
		let items = providers.flatMap { provider in
			provider._allPreviews.enumerated().map { index, preview in
				(
					name: "\(provider).\(preview.displayName ?? "\(index)")",
					view: preview.content
				)
			}
		}
		try await verifyAll(
			items,
			extraFailures: [],
			accuracy: accuracy,
			pixelTolerance: pixelTolerance,
			fileID: fileID,
			file: filePath,
			testName: testName
		)
	}

	private static func verifyAll(
		_ items: [(name: String, view: AnyView)],
		extraFailures: [String],
		accuracy: Double,
		pixelTolerance: UInt8,
		fileID: StaticString,
		file filePath: StaticString,
		testName: String
	) async throws {
		var failures = extraFailures
		for item in items {
			do {
				try await verify(
					item.view,
					name: item.name,
					accuracy: accuracy,
					pixelTolerance: pixelTolerance,
					fileID: fileID,
					file: filePath,
					testName: testName
				)
			} catch {
				failures.append("\(item.name): \(error.localizedDescription)")
			}
		}
		if !failures.isEmpty {
			throw VerificationError.multiple(failures)
		}
	}

	public static func verify<V: View>(
		_ view: V,
		name: String,
		forceRecord: Bool = Shotty.forceRecord,
		accuracy: Double = 0.99,
		pixelTolerance: UInt8 = 0,
		fileID: StaticString = #fileID,
		file filePath: StaticString = #filePath,
		testName: String = #function
	) async throws {

		let fileURL = cleanPath(
			from: name,
			fileID: fileID,
			filePath: filePath,
			testName: testName
		)
		let newCapture = try await capture(view)

		if forceRecord {
			try write(newCapture, to: fileURL)
			return
		}

		guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
			// No file yet. Save it, but fail so a human reviews the new image.
			try write(newCapture, to: fileURL)
			throw VerificationError.noReferenceFile(path: fileURL)
		}

		let oldCapture = try Data(contentsOf: fileURL)
		guard diffCheck(
			old: oldCapture,
			new: newCapture,
			accuracy: accuracy,
			pixelTolerance: pixelTolerance
		)
		else {
			throw VerificationError.diffFailure(
				reference: try storeTemporary(oldCapture),
				new: try storeTemporary(newCapture)
			)
		}
	}

	/// Overrides the screen size in points. Default: the device's screen on
	/// iOS/iPadOS, 800 x 600 on macOS.
	/// Components snapshot at natural height with width capped at the screen
	/// width; `.shottyLayout(.screen)` uses the whole screen.
	public static var screenSize: CGSize?

	#if !canImport(UIKit)
	private static let defaultScreenSize = CGSize(width: 800, height: 600)
	#endif

	/// Snapshots `view` as a component (natural size) or, when it uses
	/// `.shottyLayout(.screen)`, as a whole screen.
	///
	/// On iOS the snapshot follows `.preferredColorScheme(_:)` and is light
	/// when none is set, so it doesn't depend on the simulator's appearance.
	/// Use that modifier for dark previews:
	/// `.environment(\.colorScheme, .dark)` leaves UIKit-backed parts light.
	///
	/// On macOS the snapshot follows `.preferredColorScheme(_:)` and is light
	/// when none is set, so it doesn't depend on the Mac's appearance. Use
	/// that modifier for dark previews: `.environment(\.colorScheme, .dark)`
	/// leaves asset-catalog and `NSColor` colours light. The background is
	/// `NSColor.windowBackgroundColor`, the counterpart of iOS's
	/// `systemBackground`.
	public static func capture<V: View>(_ view: V) async throws -> Data {
		let box = ShottyLayoutBox()
		let declared = declaredLayout(in: view)
		// Endless animations (`repeatForever`) never settle; jump to the end.
		// UIKit-hosted parts (tab bar accessory) don't get this transaction,
		// but they do get the environment: views honouring Reduce Motion
		// stop their endless animations. (Underscored: the public key path
		// is get-only.)
		let view = view
			.transaction { $0.disablesAnimations = true }
			.environment(\._accessibilityReduceMotion, true)
		let probe = AnyView(
			view
				.onPreferenceChange(ShottyLayoutKey.self) { box.layout = $0 }
				.onPreferenceChange(PreferredColorSchemeKey.self) {
					box.colorScheme = $0
				}
		)
		// Natural height; width is the natural width, capped at the screen width.
		let component = AnyView(
			view
				.fixedSize(horizontal: false, vertical: true)
				.shottyHidingScrollEdgeEffects()
		)

		#if canImport(UIKit)
		// A real window, so UIKit-backed views (TextEditor), glass, `.task`
		// and `.onAppear` behave as on screen. `ImageRenderer` can't do that.
		// Without a scene the window renders nothing (blank snapshots).
		guard
			let scene = UIApplication.shared.connectedScenes
				.compactMap({ $0 as? UIWindowScene }).first
		else { throw VerificationError.noWindowScene }
		let screen = screenSize ?? scene.screen.bounds.size
		let maxWidth = screen.width
		let unlimited = CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
		let host = UIHostingController(rootView: probe)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(origin: .zero, size: screen)
		// Pinned, or the capture would follow the simulator's appearance.
		window.overrideUserInterfaceStyle = .light
		window.backgroundColor = .systemBackground
		window.rootViewController = host
		window.makeKeyAndVisible()
		defer { window.isHidden = true }

		// First pass: let the preferences arrive.
		try await Task.sleep(for: .milliseconds(50))
		// SwiftUI writes this override itself for `.preferredColorScheme`,
		// so set it again either way.
		window.overrideUserInterfaceStyle =
			box.colorScheme == .dark ? .dark : .light
		if box.colorScheme == .dark {
			// Let SwiftUI update before measuring; metrics may differ.
			try await Task.sleep(for: .milliseconds(50))
		}
		var size = screen
		if box.layout == .component, declared != .screen {
			host.safeAreaRegions = []
			host.rootView = component
			let fit = host.sizeThatFits(in: unlimited)
			size = CGSize(
				width: min(fit.width.rounded(.up), maxWidth),
				height: fit.height.rounded(.up)
			)
			window.frame = CGRect(origin: .zero, size: size)
		}
		guard size.width > 0, size.height > 0 else {
			throw VerificationError.couldNotCapture
		}
		let format = UIGraphicsImageRendererFormat()
		format.scale = scale
		let render = {
			hideCarets(in: window)
			return UIGraphicsImageRenderer(size: size, format: format)
				.image { _ in
					window.drawHierarchy(
						in: CGRect(origin: .zero, size: size),
						afterScreenUpdates: true
					)
				}
				.cgImage.flatMap(encodePNG)
		}
		_ = try await settledFrame(render)
		// Spinners and other endless Core Animation never settle. Stop the
		// clock at 0: every layer shows its model value (resting state).
		window.layer.speed = 0
		window.layer.timeOffset = 0
		guard let png = render() else { throw VerificationError.couldNotCapture }
		return png
		#else
		// Same idea as iOS: a real (offscreen) window and hosting view.
		let screen = screenSize ?? defaultScreenSize
		let maxWidth = screen.width
		let unlimited = CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
		let controller = NSHostingController(rootView: probe)
		// Shotty measures and sizes the window itself. By default the
		// controller resizes the window to the SwiftUI view, which grows the
		// hosting view past `size` and shifts or crops the capture.
		controller.sizingOptions = []
		let window = NSWindow(
			contentRect: CGRect(origin: .zero, size: screen),
			styleMask: [.borderless],
			backing: .buffered,
			defer: false
		)
		// Pinned, or dynamic colours would follow the Mac's appearance.
		window.appearance = NSAppearance(named: .aqua)
		window.contentViewController = controller
		controller.view.frame = CGRect(origin: .zero, size: screen)
		try await Task.sleep(for: .milliseconds(50))
		if box.colorScheme == .dark {
			window.appearance = NSAppearance(named: .darkAqua)
			// Let SwiftUI update before measuring; metrics may differ.
			try await Task.sleep(for: .milliseconds(50))
		}

		var size = screen
		if box.layout == .component, declared != .screen {
			controller.rootView = component
			let fit = controller.sizeThatFits(in: unlimited)
			size = CGSize(
				width: min(fit.width.rounded(.up), maxWidth),
				height: fit.height.rounded(.up)
			)
		}
		guard size.width > 0, size.height > 0 else {
			throw VerificationError.couldNotCapture
		}
		window.setContentSize(size)
		let host = controller.view
		host.frame = CGRect(origin: .zero, size: size)
		return try await settledFrame {
			// Keep the frame at `size`, so a drifted view can't shift the capture.
			if host.frame.size != size {
				window.setContentSize(size)
				host.frame = CGRect(origin: .zero, size: size)
			}
			host.layoutSubtreeIfNeeded()
			return render(host, size: size)
		}
		#endif
	}

	#if canImport(AppKit) && !canImport(UIKit)
	/// Fixed pixel size so references match across displays.
	static func render(_ host: NSView, size: CGSize) -> Data? {
		guard let rep = NSBitmapImageRep(
			bitmapDataPlanes: nil,
			pixelsWide: Int(size.width * scale),
			pixelsHigh: Int(size.height * scale),
			bitsPerSample: 8,
			samplesPerPixel: 4,
			hasAlpha: true,
			isPlanar: false,
			colorSpaceName: .deviceRGB,
			bytesPerRow: 0,
			bitsPerPixel: 0
		)
		else { return nil }
		rep.size = size
		// Dynamic colours resolve against the current drawing appearance.
		host.effectiveAppearance.performAsCurrentDrawingAppearance {
			// The window's background isn't part of the content view; without
			// this, views that draw none are recorded on transparency.
			NSGraphicsContext.saveGraphicsState()
			NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
			NSColor.windowBackgroundColor.setFill()
			CGRect(origin: .zero, size: size).fill()
			NSGraphicsContext.restoreGraphicsState()
			host.cacheDisplay(in: CGRect(origin: .zero, size: size), to: rep)
		}
		return rep.cgImage.flatMap(encodePNG)
	}
	#endif

	#if canImport(UIKit)
	/// The caret blinks, so a focused field would differ between captures.
	private static func hideCarets(in view: UIView) {
		if view is UITextInput { view.tintColor = .clear }
		for subview in view.subviews { hideCarets(in: subview) }
	}
	#endif

	/// Frames until two in a row match, so `.task` loads, sheets, popovers
	/// and animations have settled. Gives up after ~3 s and keeps the last.
	static func settledFrame(
		_ frame: () -> Data?
	) async throws -> Data {
		var last: Data?
		for _ in 0..<30 {
			try await Task.sleep(for: .milliseconds(100))
			guard let png = frame() else {
				throw VerificationError.couldNotCapture
			}
			if png == last { return png }
			last = png
		}
		guard let last else { throw VerificationError.couldNotCapture }
		return last
	}

	/// The layout set with `.shottyLayout(_:)` in the view's own type, read
	/// by name: any enum named `ShottyLayout`, from any module. Apps declare
	/// their own (cases `component`, `screen`) so they never link Shotty;
	/// a preference key from the app would be a different type here.
	static func declaredLayout(in view: Any) -> ShottyLayout? {
		var queue: [(Any, Int)] = [(view, 0)]
		var visited = 0
		// Modifiers sit near the top; the cap keeps big models cheap.
		while !queue.isEmpty, visited < 2_000 {
			let (value, depth) = queue.removeFirst()
			visited += 1
			let name = String(reflecting: type(of: value))
			if name == "ShottyLayout" || name.hasSuffix(".ShottyLayout") {
				return String(describing: value) == "screen" ? .screen : .component
			}
			guard depth < 12 else { continue }
			for child in Mirror(reflecting: value).children {
				queue.append((child.value, depth + 1))
			}
		}
		return nil
	}

	private static func encodePNG(_ image: CGImage) -> Data? {
		let data = NSMutableData()
		guard
			let destination = CGImageDestinationCreateWithData(
				data,
				UTType.png.identifier as CFString,
				1,
				nil
			)
		else { return nil }
		CGImageDestinationAddImage(destination, image, nil)
		guard CGImageDestinationFinalize(destination) else { return nil }
		return data as Data
	}

	private static func write(_ data: Data, to url: URL) throws {
		try FileManager.default.createDirectory(
			at: url.deletingLastPathComponent(),
			withIntermediateDirectories: true
		)
		try data.write(to: url)
	}

	/// `<dir of test file>/__Snapshots__/<TestFile>/<Platform>/<test>.<name>.png`
	/// Per platform, so iPhone, iPhoneDuo, iPadOS and macOS references don't clash.
	private static func cleanPath(
		from name: String,
		fileID: StaticString,
		filePath: StaticString,
		testName: String
	) -> URL {
		let source = URL(fileURLWithPath: "\(filePath)")
		let test = testName.prefix { $0 != "(" }
		let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-_."))
		let fileName = "\(test).\(name)".unicodeScalars
			.map { allowed.contains($0) ? String($0) : "_" }
			.joined()

		return source
			.deletingLastPathComponent()
			.appendingPathComponent("__Snapshots__", isDirectory: true)
			.appendingPathComponent(
				source.deletingPathExtension().lastPathComponent,
				isDirectory: true
			)
			.appendingPathComponent(platformName, isDirectory: true)
			.appendingPathComponent(fileName)
			.appendingPathExtension("png")
	}

	/// Model identifiers that get their own `iPhoneDuo` folder. From the
	/// simulator's device type; add real-device identifiers here if they differ.
	public static var foldableModels: Set<String> = ["iPhone19,4"]

	/// e.g. `iPhone19,4`. The simulator reports its simulated model in the
	/// environment; `uname` would give the Mac's.
	private static var modelIdentifier: String {
		if let model = ProcessInfo.processInfo
			.environment["SIMULATOR_MODEL_IDENTIFIER"] {
			return model
		}
		var info = utsname()
		uname(&info)
		return withUnsafeBytes(of: &info.machine) {
			String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
		}
	}

	private static var platformName: String {
		#if canImport(UIKit)
		switch UIDevice.current.userInterfaceIdiom {
		case .pad: "iPadOS"
		case .tv: "tvOS"
		case .vision: "visionOS"
		case .mac: "macCatalyst"
		case .carPlay: "carPlay"
		default: foldableModels.contains(modelIdentifier) ? "iPhoneDuo" : "iPhone"
		}
		#else
		"macOS"
		#endif
	}

	/// True when at least `accuracy` of the pixels match, a pixel matching
	/// when no RGBA channel differs by more than `pixelTolerance`.
	private static func diffCheck(
		old: Data,
		new: Data,
		accuracy: Double,
		pixelTolerance: UInt8
	) -> Bool {
		guard
			let old = pixels(of: old),
			let new = pixels(of: new),
			old.width == new.width,
			old.height == new.height
		else { return false }

		let total = old.width * old.height
		var same = 0
		for pixel in 0..<total {
			let i = pixel * 4
			let matches = (i..<i + 4).allSatisfy { channel in
				let a = old.bytes[channel]
				let b = new.bytes[channel]
				return (a > b ? a - b : b - a) <= pixelTolerance
			}
			if matches { same += 1 }
		}
		return Double(same) / Double(max(total, 1)) >= accuracy
	}

	/// Decodes to RGBA8 so images with different encodings compare equal.
	static func pixels(
		of data: Data
	) -> (width: Int, height: Int, bytes: [UInt8])? {
		guard
			let source = CGImageSourceCreateWithData(data as CFData, nil),
			let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
		else { return nil }

		let width = image.width
		let height = image.height
		var bytes = [UInt8](repeating: 0, count: width * height * 4)
		let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
			guard
				let context = CGContext(
					data: buffer.baseAddress,
					width: width,
					height: height,
					bitsPerComponent: 8,
					bytesPerRow: width * 4,
					space: CGColorSpace(name: CGColorSpace.sRGB)
						?? CGColorSpaceCreateDeviceRGB(),
					bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
				)
			else { return false }
			context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
			return true
		}
		return drawn ? (width, height, bytes) : nil
	}

	private static func storeTemporary(_ data: Data) throws -> URL {
		let url = FileManager.default.temporaryDirectory
			.appendingPathComponent("Shotty-\(UUID().uuidString).png")
		try data.write(to: url)
		return url
	}
}
