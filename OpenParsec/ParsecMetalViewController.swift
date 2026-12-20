import UIKit
import MetalKit

extension MTKView: RenderLoop {}

final class StreamMetalView: MTKView {
	var onRunChange: ((Bool) -> Void)?

	override var isPaused: Bool {
		didSet { onRunChange?(!isPaused && window != nil) }
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		refreshFrameRate()
		onRunChange?(!isPaused && window != nil)
	}

	override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
		super.traitCollectionDidChange(previousTraitCollection)
		refreshFrameRate()
	}

	func refreshFrameRate() {
		let maximum = max(window?.screen.maximumFramesPerSecond ?? 60, 1)
		let requested = SettingsHandler.preferredFramesPerSecond
		let rate = requested == 0 ? maximum : min(max(requested, 1), maximum)
		if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
	}
}

class ParsecMetalViewController: ParsecPlayground {

	var metalView: StreamMetalView!
	let metalRenderer: ParsecMetalRenderer?
	let updateImage: () -> Void

	var renderView: UIView { metalView }

	required init(viewController: UIViewController, updateImage: @escaping () -> Void) {
		self.updateImage = updateImage
		metalRenderer = MTLCreateSystemDefaultDevice().flatMap { ParsecMetalRenderer($0, updateImage) }
	}

	public func viewDidLoad() {
		metalView = StreamMetalView(frame: .zero, device: metalRenderer?.device)
		metalView.colorPixelFormat = .bgra8Unorm
		metalView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
		metalView.autoResizeDrawable = false
		metalView.refreshFrameRate()
		metalView.delegate = metalRenderer
		let renderer = metalRenderer
		metalView.onRunChange = { [weak metalView] run in
			guard let view = metalView else { return }
			renderer?.setRunning(run, layer: view.layer as? CAMetalLayer, fps: view.preferredFramesPerSecond)
		}
		ParsecBackgroundManager.shared.glkViewController = metalView
	}

	func cleanUp() {
		metalView?.isPaused = true
		metalRenderer?.reset()
	}

	func updateSize(width: CGFloat, height: CGFloat) {
		metalView.frame.size.width = width
		metalView.frame.size.height = height
		refreshFrameRate()
	}

	func refreshFrameRate() {
		metalView?.refreshFrameRate()
	}
}
