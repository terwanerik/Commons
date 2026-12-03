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
	/// Uses SwiftUI internals (see `PreviewDiscovery`); test code only.
	/// Runs all previews, then throws one error listing every failure.
	public static func verifyPreviews(
		inModule module: String,
		accuracy: Double = 0.99,
		fileID: StaticString = #fileID,
		file filePath: StaticString = #filePath,
		testName: String = #function
	) async throws {
		let (found, unsupported) = PreviewDiscovery.previews(inModule: module)
		var items = found.map { preview in
			let file = URL(fileURLWithPath: preview.fileID)
				.deletingPathExtension().lastPathComponent
			return (
				name: "\(file).\(preview.displayName ?? "line\(preview.line)")",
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
			extraFailures: unsupported.map(\.localizedDescription),
			accuracy: accuracy,
			fileID: fileID,
			file: filePath,
			testName: testName
		)
	}

	/// Verifies every preview of the given `PreviewProvider` types.
	public static func verifyPreviews(
		of providers: [any _PreviewProvider.Type],
		accuracy: Double = 0.99,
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
			fileID: fileID,
			file: filePath,
			testName: testName
		)
	}

	private static func verifyAll(
		_ items: [(name: String, view: AnyView)],
		extraFailures: [String],
		accuracy: Double,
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
		guard diffCheck(old: oldCapture, new: newCapture, accuracy: accuracy)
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
	public static func capture<V: View>(_ view: V) async throws -> Data {
		let box = ShottyLayoutBox()
		let probe = AnyView(
			view.onPreferenceChange(ShottyLayoutKey.self) { box.layout = $0 }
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
		window.backgroundColor = .systemBackground
		window.rootViewController = host
		window.makeKeyAndVisible()
		defer { window.isHidden = true }

		// First pass: let the layout preference arrive.
		try await Task.sleep(for: .milliseconds(50))
		var size = screen
		if box.layout == .component {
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
		// Let `.task` / `.onAppear` loads settle.
		try await Task.sleep(for: .milliseconds(100))

		let format = UIGraphicsImageRendererFormat()
		format.scale = scale
		let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
			window.drawHierarchy(
				in: CGRect(origin: .zero, size: size),
				afterScreenUpdates: true
			)
		}
		guard let cgImage = image.cgImage, let png = encodePNG(cgImage)
		else { throw VerificationError.couldNotCapture }
		return png
		#else
		// Same idea as iOS: a real (offscreen) window and hosting view.
		let screen = screenSize ?? defaultScreenSize
		let maxWidth = screen.width
		let unlimited = CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
		let controller = NSHostingController(rootView: probe)
		let window = NSWindow(
			contentRect: CGRect(origin: .zero, size: screen),
			styleMask: [.borderless],
			backing: .buffered,
			defer: false
		)
		window.contentViewController = controller
		controller.view.frame = CGRect(origin: .zero, size: screen)
		try await Task.sleep(for: .milliseconds(50))

		var size = screen
		if box.layout == .component {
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
		host.layoutSubtreeIfNeeded()
		try await Task.sleep(for: .milliseconds(100))
		host.layoutSubtreeIfNeeded()

		// Fixed pixel size so references match across displays.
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
		else { throw VerificationError.couldNotCapture }
		rep.size = size
		host.cacheDisplay(in: host.bounds, to: rep)
		guard let cgImage = rep.cgImage, let png = encodePNG(cgImage)
		else { throw VerificationError.couldNotCapture }
		return png
		#endif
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

	/// True when at least `accuracy` of the pixels are identical.
	private static func diffCheck(
		old: Data,
		new: Data,
		accuracy: Double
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
			if old.bytes[i..<i + 4] == new.bytes[i..<i + 4] { same += 1 }
		}
		return Double(same) / Double(max(total, 1)) >= accuracy
	}

	/// Decodes to RGBA8 so images with different encodings compare equal.
	private static func pixels(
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
