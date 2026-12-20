// import SwiftUI
// import GLKit
//
// struct ParsecGLKViewController: UIViewControllerRepresentable
// {
//	let glkView = GLKView()
//	let glkViewController = GLKViewController()
//	let onBeforeRender:() -> Void
//
//	func makeCoordinator() -> ParsecGLKRenderer
//	{
//		ParsecGLKRenderer(glkView, glkViewController, onBeforeRender)
//	}
//
//	func makeUIViewController(context: UIViewControllerRepresentableContext<ParsecGLKViewController>) -> GLKViewController
//	{
//		glkView.context = EAGLContext(api:.openGLES3)!
//		glkViewController.view = glkView
//		glkViewController.preferredFramesPerSecond = 60
//		return glkViewController
//	}
//
//	func updateUIViewController(_ uiViewController:GLKViewController, context: UIViewControllerRepresentableContext<ParsecGLKViewController>) { }
// }

import UIKit
import GLKit

final class StreamGLKView: GLKView {
	var onDisplayChange: (() -> Void)?

	override func didMoveToWindow() {
		super.didMoveToWindow()
		onDisplayChange?()
	}

	override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
		super.traitCollectionDidChange(previousTraitCollection)
		onDisplayChange?()
	}
}

class ParsecGLKViewController: ParsecPlayground {

	var glkView: StreamGLKView!
	let glkViewController = GLKViewController()
	var glkRenderer: ParsecGLKRenderer!
	let updateImage: () -> Void

	weak var viewController: UIViewController?

	required init(viewController: UIViewController, updateImage: @escaping () -> Void) {
		self.viewController = viewController
		self.updateImage = updateImage
	}

	public func viewDidLoad() {
		glkView = StreamGLKView(frame: .zero)
		glkView.onDisplayChange = { [weak self] in self?.refreshFrameRate() }
		glkRenderer = ParsecGLKRenderer(glkView, glkViewController, updateImage)
		self.viewController?.view.addSubview(glkView)
		setupGLKViewController()
		ParsecBackgroundManager.shared.glkViewController = glkViewController

	}

	private func setupGLKViewController() {
		glkView.context = EAGLContext(api: .openGLES3)!
		glkViewController.view = glkView

		refreshFrameRate()

		if let parent = viewController {
			parent.addChild(glkViewController)
			parent.view.addSubview(glkViewController.view)
			glkViewController.didMove(toParent: parent)
		}
	}

	var eaglContext: EAGLContext? {
		return glkView?.context
	}

	var renderView: UIView { glkView }

	func cleanUp() {
		guard let context = eaglContext else { return }
		EAGLContext.setCurrent(context)
		CParsec.glDestroy()
	}

	func updateSize(width: CGFloat, height: CGFloat) {
		glkView.bounds.size = CGSize(width: width, height: height)
		glkView.center = CGPoint(x: width / 2, y: height / 2)
		refreshFrameRate()
	}

	func refreshFrameRate() {
		let maximum = max(glkView?.window?.screen.maximumFramesPerSecond ?? 60, 1)
		let requested = SettingsHandler.preferredFramesPerSecond
		let rate = requested == 0 ? maximum : min(max(requested, 1), maximum)
		if glkViewController.preferredFramesPerSecond != rate {
			glkViewController.preferredFramesPerSecond = rate
		}
	}

}
