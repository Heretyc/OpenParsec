import Foundation
import UIKit
import ParsecSDK
import QuartzCore
import GameController
import os

protocol ParsecPlayground {
	init(viewController: UIViewController, updateImage: @escaping () -> Void)
	var renderView: UIView { get }
	func viewDidLoad()
	func cleanUp()
	func updateSize(width: CGFloat, height: CGFloat)
}

class ParsecViewController: UIViewController, UIScrollViewDelegate, ParsecTouchInputDelegate {
	let adaptive = AdaptiveDisplay.enabled
	private let fullscreenHostID: String
	private(set) var fullscreen: Bool
	private var relativeDesktopZoom: CGFloat = 1
	private var desktopBaseZoom: CGFloat = 1
	private var decodedDesktopSize: CGSize = .zero
	var glkView: ParsecPlayground!
	var gamePadController: GamepadController!
	var touchController: TouchController!
	var u: UIImageView?
	var lastImg: CGImage?
    var lastMouseX: Int32 = -1
    var lastMouseY: Int32 = -1
    var lastCursorHidden: Bool = false
	var zoomEnabled = false
	var appliedRenderScale: CGFloat = 0       // last contentScaleFactor applied (avoids redundant reallocations)
	let maxRenderScale: CGFloat = 6.0         // cap on drawable density
	var clickHoldActive = false        // left button held via long-press or tap-then-drag
	var tapDragCandidate = false
	var tapDragActive = false
	var suppressSingleFingerTap = false
	var lastTapTime: CFTimeInterval?
	var lastTapScreen: CGPoint = .zero
	let tapDragInterval: CFTimeInterval = 0.3
	let tapDragRadius: CGFloat = 44.0
	// Flick-to-glide momentum (cursor glide can be disabled in Settings).
	var momentumLink: CADisplayLink?
	var cursorMomentumActive = false
	var scrollMomentumActive = false
	var edgeScrollActive = false
	var edgeScrollPoint: CGPoint = .zero
	var edgeScrollLastTick: CFTimeInterval = 0
	let edgeScrollMargin: CGFloat = 44.0
	let edgeScrollMaxSpeed: CGFloat = 900.0
	var cursorVelocity: CGPoint = .zero     // content points / sec
	var scrollVelocity: Float = 0.0         // wheel units / sec
	var lastCursorMoveTime: CFTimeInterval = 0
	var lastScrollMoveTime: CFTimeInterval = 0
	let flingMinSpeed: CGFloat = 80.0       // min release speed (content pts/sec) to start a cursor glide
	let cursorStopSpeed: CGFloat = 40.0     // end the glide below this speed (lower = gentler, less abrupt)
	let cursorDecayPerSec: Double = 0.08    // fraction of speed left after 1s (bigger = longer glide)
	let scrollStartSpeed: Float = 800.0     // min release speed (wheel units/sec) to start a scroll glide
	let scrollStopSpeed: Float = 200.0
	let scrollDecayPerSec: Double = 0.004
	// A left click fires only if the finger barely moved (else it's a cursor nudge).
	var cursorDidMoveThisTouch = false
	var singleTouchStartScreen: CGPoint = .zero
	let tapMoveSlop: CGFloat = 4.0          // finger movement (pts) above which a touch is a drag, not a tap
	let staleTouchThreshold: TimeInterval = 1.5   // a touch idle this long vs an actively-moving one is a ghost
	let staleMoveSlop: CGFloat = 24.0        // the moving finger must travel this far before a ghost is swept
	var twoFingerDidMove = false            // true once a 2-finger gesture became a pinch/scroll (suppresses right-click)

	var mouseSensitivity: Float { Float(SettingsHandler.mouseSensitivity) }
	// Two-finger scroll-wheel accumulation, kept separate from cursor movement.
	var lastScrollTranslation: CGPoint = .zero
	var accumulatedScrollY: Float = 0.0
	var scrollWheelSpeed: Float { Float(SettingsHandler.scrollSensitivity) * 2.3 }

	// Input-driven cursor + viewport state (manual touch handling via TouchOverlayView).
	var touchOverlay: TouchOverlayView!
	var cursorContentPos: CGPoint = .zero
	var isDragging = false
	var twoFingerResidual = false       // leftover finger after a 2-finger gesture; inert until full lift
	var activeTouches: [UITouch] = []   // ordered; first two drive pinch / scroll
	var touchOrigins: [UITouch: CGPoint] = [:]   // begin location per touch, for ghost-sweep movement test

	enum TwoFingerMode { case undecided, zoom, scroll }
	var twoFingerMode: TwoFingerMode = .undecided
	var startPinchDistance: CGFloat = 0
	var lastPinchDistance: CGFloat = 0
	var startTwoFingerMidpoint: CGPoint = .zero
	var lastTwoFingerMidpoint: CGPoint = .zero

	var keyboardAccessoriesView: UIView?
	var keyboardHeight: CGFloat = 0.0
	var keyboardVisible: Bool = false
	var pinnedToKeyboard = false
	var onKeyboardCoversPicture: (() -> Void)?
	private var panHandle: UIImageView?
	private var keyScrollView: UIScrollView?
	private var keyBarDone: UIButton?
	private var panStartOffset: CGPoint = .zero
	private var keyboardCoversPicture: Bool { keyboardHeight > 0 && !pinnedToKeyboard }
	var onKeyboardVisibilityChanged: ((Bool) -> Void)?
	var keysPaused = false {
		didSet {
			if keysPaused && (hardwareKeyboard != nil || !keyboardObservers.isEmpty) { resetKeyState() }
		}
	}
	private var koreanKeyboard = KoreanKeyboardRouter()
	private var hardwareKeyboard: GCKeyboard?
	private var keyboardObservers: [NSObjectProtocol] = []
	private var lastHardwareKeyTime: TimeInterval = 0
	var onMenuEdgeSwipe: (() -> Void)?
	var menuEdgeSwipe: UIScreenEdgePanGestureRecognizer?
	var menuEdgeSwipeRight: UIScreenEdgePanGestureRecognizer?
	var scrollView: UIScrollView!
	var contentView: UIView!
	private var lastViewportLayout: StreamViewport.Layout?
	private var lastDisplayScale: CGFloat = 0
	private var lastDisplayRate: Int?
	private var observedDisplayRate: Int?
	private var isStreamVisible = false
	private let resolutionUpdate = ViewportResolutionUpdate()
	private lazy var resolutionBridge = CParsec.parsecImpl as? ParsecSDKBridge
	lazy var resolutionStatus = resolutionBridge?.resolutionStatus ?? ResolutionStatus()
	private var keyboardFrameInScreen: CGRect?
	private var tabletopTouchpadGesture = false
	private var directTouchButtonDown = false
	private var suppressedTouches: Set<UITouch> = []
	private var trackpadView: UIView?
	private var trackpadKeyboardButton: UIButton?
	private var cursorClipView: UIView?
	private var workspaceFocused = true
	private var keyboardBeforeFocusLoss = false
	private var postureKeyboardPolicy = PostureKeyboardPolicy()
	private var keyboardRequestGeneration = 0
	var onStreamViewportChanged: ((CGRect) -> Void)?
	var displayScale: CGFloat {
		let scale = view.traitCollection.displayScale
		return scale > 0 ? scale : max(1, view.window?.screen.scale ?? 1)
	}
	private var usesTouchpadInput: Bool { SettingsHandler.cursorMode == .touchpad || tabletopTouchpadGesture }
	private var streamIsActive: Bool {
		workspaceFocused && isStreamVisible && view.window?.windowScene?.activationState == .foregroundActive && ParsecBackgroundManager.shared.hasActiveConnection
	}

	override var prefersPointerLocked: Bool {
		return workspaceFocused
	}

	func setWorkspaceFocus(_ focused: Bool) {
		guard focused != workspaceFocused else { return }
		workspaceFocused = focused
		keyboardRequestGeneration += 1
		guard isViewLoaded else { return }
		if focused {
			if isStreamVisible {
				applyKoreanKeyboardSetting()
				if SettingsHandler.clipboardSync { ClipboardSync.shared.start() }
				if keyboardBeforeFocusLoss { requestKeyboardPresentation(true) }
				reconcilePostureKeyboard()
			}
		} else {
			keyboardBeforeFocusLoss = keyboardVisible
			stopHardwareKeyboard()
			flushAllTouches()
			resetKeyState()
			clearToolbarModifiers(sendToHost: true)
			if ParsecBackgroundManager.shared.hasActiveConnection { CParsec.sendReleaseMessage() }
			ClipboardSync.shared.stop()
			resignFirstResponder()
			clearKeyboardPresentation()
		}
		parent?.setChildViewControllerForPointerLock(focused ? self : nil)
		setNeedsUpdateOfPrefersPointerLocked()
		updateTrackpadControls()
	}

	var onPointerNotCaptured: (() -> Void)?
	private var pointerHintShown = false

	override var prefersHomeIndicatorAutoHidden: Bool {
		return true
	}

	init() {
		let hostID = DesktopWorkspace.shared.primaryID ?? ""
		fullscreenHostID = hostID
		fullscreen = AdaptiveDisplay.fullscreen(hostID)
		super.init(nibName: nil, bundle: nil)
		zoomEnabled = adaptive
		SettingsHandler.configurePrimaryViewport(adaptive: adaptive)

		let update: () -> Void = { [weak self] in self?.updateImage() }
		let metal = SettingsHandler.renderer == .metal && !ParsecMetalRenderer.unusable ? ParsecMetalViewController(viewController: self, updateImage: update) : nil
		if let metal = metal, let renderer = metal.metalRenderer {
			self.glkView = metal
			CParsec.runningRenderer = .metal
			appNote("[renderer] metal")
			renderer.onUndrawable = { why in
				ParsecMetalRenderer.unusable = true
				appNote("[renderer] metal could not draw the stream (\(why)), switching to opengl")
				ParsecBackgroundManager.shared.onRendererFallback?()
			}
		} else {
			CParsec.runningRenderer = .opengl
			appNote("[renderer] opengl")
			if metal != nil {
				os_log("%{public}@", log: sdkLog, type: .error, "metal could not start, using opengl")
			}
			self.glkView = ParsecGLKViewController(viewController: self, updateImage: update)
		}

		self.gamePadController = GamepadController()
		self.touchController = TouchController()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func computeRenderScale() -> CGFloat {
		let nativeScale = displayScale
		guard scrollView.zoomScale > 1.01 else { return nativeScale }
		let vw = glkView.renderView.bounds.width
		let vh = glkView.renderView.bounds.height
		let sw = CGFloat(CParsec.hostWidth)
		let sh = CGFloat(CParsec.hostHeight)
		guard vw > 0, vh > 0, sw > 0, sh > 0 else { return nativeScale }
		// Match the drawable to the source so zoom stays crisp without rendering wasted pixels.
		let needed = max(sw / vw, sh / vh)
		return min(maxRenderScale, max(nativeScale, needed))
	}

	func updateRenderScale() {
		let target = computeRenderScale()
		if abs(target - appliedRenderScale) > 0.01 {
			appliedRenderScale = target
			DispatchQueue.main.async { [weak self] in
				self?.glkView.renderView.contentScaleFactor = target
			}
		}
	}

	func updateImage() {
		if adaptive {
			let decoded = CGSize(width: CGFloat(CParsec.hostWidth), height: CGFloat(CParsec.hostHeight))
			if decoded != decodedDesktopSize { applyAdaptiveDesktopZoom() }
		}
		updateRenderScale()
        // Optimization: Snap current valus
        let currentMouseX = CParsec.mouseInfo.mouseX
        let currentMouseY = CParsec.mouseInfo.mouseY
        let currentHidden = CParsec.mouseInfo.cursorHidden
        let currentImg = CParsec.mouseInfo.cursorImg

        // Skip if nothing changed
        if currentMouseX == lastMouseX &&
           currentMouseY == lastMouseY &&
           currentHidden == lastCursorHidden &&
           currentImg == lastImg {
            return
        }

        lastMouseX = currentMouseX
        lastMouseY = currentMouseY
        lastCursorHidden = currentHidden

		if currentImg != nil && !currentHidden {
			u?.isHidden = false
			if lastImg != currentImg {
				u!.image = UIImage(cgImage: currentImg!)
				lastImg = currentImg!
			}

			// While dragging, the touch handler owns the cursor position and viewport (smooth,
			// input-driven). When idle, follow the host's reported cursor so host- or keyboard-
			// driven moves are reflected and any prediction drift is corrected.
			if !isDragging && !clickHoldActive && !cursorMomentumActive {
				let fingerSet = !usesTouchpadInput
					&& abs(cursorContentPos.x - CGFloat(currentMouseX)) < 1
					&& abs(cursorContentPos.y - CGFloat(currentMouseY)) < 1
				cursorContentPos = CGPoint(x: CGFloat(currentMouseX), y: CGFloat(currentMouseY))
				positionCursorOverlay()
				if scrollView.zoomScale > 1.0 || (adaptive && fullscreen) {
					if !fingerSet {
						centerViewportOnCursorPos()
						positionCursorOverlay()
					}
				} else {
					// Not zoomed: keep the cursor above the on-screen keyboard.
					keepCursorAboveKeyboard()
				}
			}
		} else {
			u?.isHidden = true
		}
	}

	func applyFrameRate() {
		(glkView as? ParsecMetalViewController)?.refreshFrameRate()
		(glkView as? ParsecGLKViewController)?.refreshFrameRate()
	}

	override func loadView() {
		let layoutView = StreamLayoutView()
		layoutView.onRegionsChanged = { [weak self] in self?.view.setNeedsLayout() }
		view = layoutView
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		if let layout = lastViewportLayout { onStreamViewportChanged?(layout.videoFrame) }
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		for name in [ParsecSDKBridge.videoReady, Notification.Name.resolutionIntervalChanged] {
			NotificationCenter.default.addObserver(self, selector: #selector(rescheduleResolution), name: name, object: nil)
		}
		view.backgroundColor = .black

		// ScrollView Setup
		scrollView = UIScrollView(frame: view.bounds)
		scrollView.delegate = self
		scrollView.minimumZoomScale = 1.0
		scrollView.maximumZoomScale = 5.0
		scrollView.autoresizingMask = []
		// The scroll view is a programmatically-driven zoom/pan container only. Every touch is
		// owned by touchOverlay (created below); the scroll view's own gestures are disabled so
		// they can never race with or swallow our cursor / pinch / scroll handling.
		scrollView.panGestureRecognizer.isEnabled = false
		scrollView.pinchGestureRecognizer?.isEnabled = false
		scrollView.isScrollEnabled = false
		scrollView.bouncesZoom = false
		if adaptive { scrollView.contentInsetAdjustmentBehavior = .never }
		view.addSubview(scrollView)
		if #available(iOS 18.0, *) {
			let gamepadEvents = GCEventInteraction()
			gamepadEvents.handledEventTypes = .gamepad
			view.addInteraction(gamepadEvents)
		}

        // ContentView
		contentView = UIView(frame: view.bounds)
		scrollView.addSubview(contentView)
		scrollView.contentSize = view.bounds.size

        // Initialize GLKView
		glkView.viewDidLoad()

		// Move GLKView to ContentView
		// glkView.viewDidLoad() adds the view to 'view', we need to move it.
		glkView.renderView.removeFromSuperview()
		contentView.addSubview(glkView.renderView)

		if #available(iOS 15.0, *) {
			if SettingsHandler.enablePiP {
				if let parsecGLK = glkView as? ParsecGLKViewController, let eaglContext = parsecGLK.eaglContext {
					PictureInPictureManager.shared.setup(sourceView: view, glContext: eaglContext)
				} else if glkView is ParsecMetalViewController {
					PictureInPictureManager.shared.setup(sourceView: view, glContext: nil)
				}
			}
		}

		touchController.viewDidLoad()
		gamePadController.viewDidLoad()

		// Touch overlay: a transparent sibling ON TOP of the scroll view (and above the gamepad /
		// touch controllers) that captures every raw touch and routes it deterministically
		// (1 finger = cursor, 2 fingers = pinch / scroll). Added before the cursor image and the
		// keyboard toolbar so those stay on top of it.
		let trackpad = UIView()
		trackpad.backgroundColor = .secondarySystemBackground
		trackpad.isUserInteractionEnabled = false
		let label = UILabel()
		label.text = "Trackpad"
		label.textColor = .secondaryLabel
		label.font = .preferredFont(forTextStyle: .caption1)
		label.textAlignment = .center
		label.translatesAutoresizingMaskIntoConstraints = false
		trackpad.addSubview(label)
		NSLayoutConstraint.activate([
			label.centerXAnchor.constraint(equalTo: trackpad.centerXAnchor),
			label.centerYAnchor.constraint(equalTo: trackpad.centerYAnchor)
		])
		trackpad.accessibilityLabel = "Trackpad. Move one finger to move the cursor, tap to click, or use two fingers to scroll."
		trackpad.isAccessibilityElement = true
		view.addSubview(trackpad)
		trackpadView = trackpad

		touchOverlay = TouchOverlayView(frame: view.bounds)
		touchOverlay.backgroundColor = .clear
		touchOverlay.isMultipleTouchEnabled = true
		touchOverlay.autoresizingMask = []
		touchOverlay.inputDelegate = self
		view.addSubview(touchOverlay)

		let keyboardButton = UIButton(type: .system)
		keyboardButton.setImage(UIImage(systemName: "keyboard"), for: .normal)
		keyboardButton.setTitle(" Keyboard", for: .normal)
		keyboardButton.backgroundColor = .tertiarySystemBackground
		keyboardButton.layer.cornerRadius = 10
		keyboardButton.addTarget(self, action: #selector(toggleTrackpadKeyboard), for: .touchUpInside)
		keyboardButton.accessibilityLabel = "Show keyboard"
		view.addSubview(keyboardButton)
		trackpadKeyboardButton = keyboardButton

		// Cursor is a screen-space overlay ON TOP of everything (not inside the scroll view), so the
		// zoom transform never scales it - keeping it crisp and a constant on-screen size.
		u = UIImageView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
		u!.isUserInteractionEnabled = false
		let cursorClip = UIView(frame: view.bounds)
		cursorClip.isUserInteractionEnabled = false
		cursorClip.clipsToBounds = true
		cursorClip.addSubview(u!)
		view.addSubview(cursorClip)
		cursorClipView = cursorClip

		setNeedsUpdateOfPrefersPointerLocked()

		let pointerInteraction = UIPointerInteraction(delegate: self)
		view.addInteraction(pointerInteraction)

		view.isMultipleTouchEnabled = true
		view.isUserInteractionEnabled = true

		// All gestures (cursor, pinch-zoom, two-finger scroll) are handled in the
		// ParsecTouchInputDelegate methods below, driven by touchOverlay's raw touches.

		// Add tap gesture recognizer for single-finger touch
		let singleFingerTapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleSingleFingerTap(_:)))
		singleFingerTapGestureRecognizer.numberOfTouchesRequired = 1
		singleFingerTapGestureRecognizer.allowedTouchTypes = [0, 2]
		// Let the overlay see the real touch end so no phantom finger lingers.
		singleFingerTapGestureRecognizer.cancelsTouchesInView = false
		singleFingerTapGestureRecognizer.delaysTouchesEnded = false
		view.addGestureRecognizer(singleFingerTapGestureRecognizer)

		// Add tap gesture recognizer for two-finger touch
		let twoFingerTapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
		twoFingerTapGestureRecognizer.numberOfTouchesRequired = 2
		twoFingerTapGestureRecognizer.allowedTouchTypes = [0]
		twoFingerTapGestureRecognizer.cancelsTouchesInView = false
		twoFingerTapGestureRecognizer.delaysTouchesEnded = false
		view.addGestureRecognizer(twoFingerTapGestureRecognizer)
		//		view.frame = CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: UIScreen.main.bounds.height)
		//		view.backgroundColor = UIColor(red: 0x66, green: 0xcc, blue: 0xff, alpha: 1.0)

		let threeFingerTapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleThreeFinderTap(_:)))
		threeFingerTapGestureRecognizer.numberOfTouchesRequired = 3
		threeFingerTapGestureRecognizer.allowedTouchTypes = [0]
		threeFingerTapGestureRecognizer.cancelsTouchesInView = false
		threeFingerTapGestureRecognizer.delaysTouchesEnded = false
		view.addGestureRecognizer(threeFingerTapGestureRecognizer)

		let longPressGestureRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
		longPressGestureRecognizer.numberOfTouchesRequired = 1
		longPressGestureRecognizer.allowedTouchTypes = [0, 2]
		longPressGestureRecognizer.allowableMovement = 40
		// Don't cancel the overlay's touch, so the click-hold button can be released on lift.
		longPressGestureRecognizer.cancelsTouchesInView = false
		view.addGestureRecognizer(longPressGestureRecognizer)

		menuEdgeSwipe = addMenuEdgeSwipe(.left)
		menuEdgeSwipeRight = addMenuEdgeSwipe(.right)

		NotificationCenter.default.addObserver(
			self,
			selector: #selector(keyboardWillShow),
			name: UIResponder.keyboardWillChangeFrameNotification,
			object: nil
		)
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(inputWasReleased),
			name: NSNotification.Name("ParsecInputReleased"),
			object: nil
		)

		NotificationCenter.default.addObserver(
			self,
			selector: #selector(keyboardWillHide),
			name: UIResponder.keyboardWillHideNotification,
			object: nil
		)

		// Backgrounding / Control Center / system alerts can orphan touches; flush on resign.
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(appWillResignActive(_:)),
			name: UIScene.willDeactivateNotification,
			object: nil
		)
		NotificationCenter.default.addObserver(self, selector: #selector(sceneDidBecomeActive(_:)),
			name: UIScene.didActivateNotification, object: nil)
		for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
			NotificationCenter.default.addObserver(self, selector: #selector(hardwareKeyboardAvailabilityChanged),
				name: name, object: nil)
		}
	}

	@objc private func hardwareKeyboardAvailabilityChanged() {
		DispatchQueue.main.async { [weak self] in self?.reconcilePostureKeyboard() }
	}

	override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
		super.viewWillTransition(to: size, with: coordinator)
		coordinator.animate(alongsideTransition: { [weak self] _ in
			self?.view.setNeedsLayout()
		}, completion: { [weak self] _ in
			self?.view.setNeedsLayout()
		})
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard scrollView != nil, touchOverlay != nil else { return }
		let layout = streamViewportLayout(in: view.bounds)
		let frame = layout.videoFrame
		let scale = displayScale
		guard frame.width > 0, frame.height > 0 else {
			cancelResolution()
			lastViewportLayout = nil
			flushAllTouches()
			return
		}
		let rate = SettingsHandler.frameRate
		let rateChanged = observedDisplayRate != rate
		observedDisplayRate = rate
		if layout == lastViewportLayout && scale == lastDisplayScale {
			reconcilePostureKeyboard()
			updateTrackpadControls()
			if rateChanged {
				applyFrameRate()
				scheduleClientResolution(for: frame.size, scale: scale)
			}
			return
		}
		// Save before resetting zoom because scroll delegates may request layout.
		lastViewportLayout = layout
		lastDisplayScale = scale
		flushAllTouches()
		resetKeyState()
		if adaptive { scrollView.minimumZoomScale = 1 }
		scrollView.setZoomScale(1, animated: false)
		scrollView.contentInset = .zero
		scrollView.contentOffset = .zero
		pinnedToKeyboard = false
		scrollView.frame = frame
		cursorClipView?.frame = frame
		touchOverlay.frame = view.bounds
		trackpadView?.frame = layout.trackpadFrame ?? .zero
		trackpadView?.isHidden = layout.trackpadFrame == nil
		contentView.frame = CGRect(origin: .zero, size: frame.size)
		scrollView.contentSize = frame.size
		glkView.updateSize(width: frame.width, height: frame.height)
		updateRenderScale()
		applyFrameRate()
		CParsec.setFrame(frame.width, frame.height, scale)
		if adaptive {
			let pointer = CParsec.mouseInfo
			cursorContentPos = pointer.cursorHidden || pointer.mousePositionRelative || pointer.cursorImg == nil
				? CGPoint(x: frame.width / 2, y: frame.height / 2)
				: clampToContent(CGPoint(x: CGFloat(pointer.mouseX), y: CGFloat(pointer.mouseY)))
			applyAdaptiveDesktopZoom()
		} else {
			cursorContentPos = clampToContent(cursorContentPos)
		}
		positionCursorOverlay()
		clearToolbarModifiers(sendToHost: true)
		keyboardAccessoriesView = nil
		if keyboardVisible { reloadInputViews() }
		if let keyboardFrameInScreen = keyboardFrameInScreen, keyboardVisible {
			keyboardWillShow(notification: NSNotification(name: UIResponder.keyboardWillChangeFrameNotification,
				object: nil, userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboardFrameInScreen)]))
		}
		scheduleClientResolution(for: frame.size, scale: scale)
		onStreamViewportChanged?(frame)
		reconcilePostureKeyboard()
		updateTrackpadControls()
	}

	private func reconcilePostureKeyboard() {
		guard let layout = lastViewportLayout else { return }
		if let visible = postureKeyboardPolicy.update(posture: layout.posture, focused: streamIsActive,
			hardwareKeyboard: GCKeyboard.coalesced != nil, keyboardVisible: keyboardVisible) {
			requestKeyboardPresentation(visible)
		}
	}

	private func updateTrackpadControls() {
		guard let button = trackpadKeyboardButton else { return }
		guard let frame = lastViewportLayout?.trackpadFrame, frame.width >= 80, frame.height >= 60 else {
			button.isHidden = true
			return
		}
		let available = view.safeAreaLayoutGuide.layoutFrame.intersection(frame)
		guard !available.isNull, available.width >= 80, available.height >= 48 else {
			button.isHidden = true
			return
		}
		button.frame = CGRect(x: available.midX - min(136, available.width - 16) / 2,
			y: available.minY + 8, width: min(136, available.width - 16), height: 44)
		button.isHidden = false
		button.isEnabled = workspaceFocused
		button.setTitle(keyboardVisible ? " Hide keyboard" : " Keyboard", for: .normal)
		button.accessibilityLabel = keyboardVisible ? "Hide keyboard" : "Show keyboard"
	}

	@objc private func toggleTrackpadKeyboard() {
		setKeyboardVisible(!keyboardVisible)
	}

	func streamViewportFrame(in bounds: CGRect) -> CGRect {
		streamViewportLayout(in: bounds).videoFrame
	}

	private func streamViewportLayout(in bounds: CGRect) -> StreamViewport.Layout {
		if let layoutView = view as? StreamLayoutView {
			var layout = StreamViewport.layout(in: bounds, partiallyOpen: !layoutView.foldFrames.isEmpty,
				folds: layoutView.foldFrames, occlusions: layoutView.occlusionFrames)
			if adaptive, layout.posture == .flat { layout.videoFrame = bounds }
			return layout
		}
		return StreamViewport.layout(in: bounds, partiallyOpen: false, folds: [])
	}

	private func cancelResolution() {
		resolutionUpdate.cancel()
		if resolutionStatus.countdown != nil { resolutionStatus.countdown = nil }
	}

	@objc private func rescheduleResolution() {
		guard let layout = lastViewportLayout else { return }
		scheduleClientResolution(for: layout.videoFrame.size, scale: displayScale)
	}

	private var adaptiveTarget = AdaptiveTarget()

	func clientPixels(for size: CGSize, scale: CGFloat) -> CGSize? {
		if adaptive { return adaptiveTarget.resolve(AdaptiveDisplay.innerPixels(view.window)) }
		var area = size
		if let window = view.window, let layout = lastViewportLayout {
			area = StreamViewport.clientArea(layout: layout, window: window.bounds.size,
				display: window.screen.bounds.size, split: DesktopWorkspace.shared.split != nil)
		}
		return StreamViewport.pixelSize(area, scale: scale)
	}

	func manualResolution(_ choice: ParsecResolution) {
		cancelResolution()
		guard let bridge = resolutionBridge, bridge === (CParsec.parsecImpl as? ParsecSDKBridge) else { return }
		let size: CGSize
		if adaptive && choice == .client {
			guard let target = adaptiveTarget.resolve(AdaptiveDisplay.innerPixels(view.window)) else {
				bridge.resolutionGate = ResolutionGate()
				resolutionStatus.requested = nil
				DataManager.model.resolutionX = 0
				DataManager.model.resolutionY = 0
				return
			}
			size = target
		} else {
			size = CGSize(width: choice.width, height: choice.height)
		}
		bridge.resolutionGate.record(size, now: ProcessInfo.processInfo.systemUptime)
		resolutionStatus.requested = choice == .client ? size : nil
		DataManager.model.resolutionX = Int(size.width)
		DataManager.model.resolutionY = Int(size.height)
	}

	private func scheduleClientResolution(for size: CGSize, scale: CGFloat) {
		guard let pixels = clientPixels(for: size, scale: scale) else {
			cancelResolution()
			if adaptive, isStreamVisible, view.window?.windowScene?.activationState == .foregroundActive,
				let bridge = resolutionBridge, bridge === (CParsec.parsecImpl as? ParsecSDKBridge),
				bridge.needsInitialPreferences {
				// Keep the reported host mode while applying the session's bitrate and FPS.
				bridge.updateHostVideoConfig()
			}
			return
		}
		ParsecResolution.updateClientResolution(width: Int(pixels.width), height: Int(pixels.height))
		if resolutionBridge?.resolutionGate.requested == pixels { cancelResolution() }
		resolutionUpdate.schedule { [weak self] in self?.applyStableResolution(pixels) }
	}

	private func applyStableResolution(_ pixels: CGSize) {
		guard isStreamVisible, view.window?.windowScene?.activationState == .foregroundActive,
			ParsecBackgroundManager.shared.hasActiveConnection, let bridge = resolutionBridge,
			bridge === (CParsec.parsecImpl as? ParsecSDKBridge), bridge.didSetResolution else {
			cancelResolution()
			return
		}
		let rate = SettingsHandler.frameRate
		let rateChanged = SettingsHandler.preferredFramesPerSecond == 0 &&
			lastDisplayRate != nil && lastDisplayRate != rate
		lastDisplayRate = rate
		let now = ProcessInfo.processInfo.systemUptime
		let interval = SettingsHandler.resolutionInterval(for: bridge.resolutionHost)
		let decision = SettingsHandler.resolution == .client ?
			bridge.resolutionGate.decision(target: pixels, now: now, interval: interval) : .unchanged
		switch decision {
		case .wait(let countdown):
			resolutionStatus.countdown = countdown
			resolutionUpdate.schedule(after: countdown.end - now) { [weak self] in
				self?.applyStableResolution(pixels)
			}
		case .unchanged:
			cancelResolution()
		case .send:
			cancelResolution()
			DataManager.model.resolutionX = Int(pixels.width)
			DataManager.model.resolutionY = Int(pixels.height)
			bridge.updateHostVideoConfig()
			bridge.resolutionGate.record(pixels, now: now)
			resolutionStatus.requested = pixels
			return
		}
		if (rateChanged && !adaptive) || (adaptive && bridge.needsInitialPreferences) { bridge.updateHostVideoConfig() }
	}

	@objc private func sceneDidBecomeActive(_ notification: Notification) {
		guard let scene = notification.object as? UIScene, scene === view.window?.windowScene else { return }
		view.setNeedsLayout()
		view.layoutIfNeeded()
		if let layout = lastViewportLayout {
			scheduleClientResolution(for: layout.videoFrame.size, scale: displayScale)
		}
		reconcilePostureKeyboard()
	}

	deinit { NotificationCenter.default.removeObserver(self) }

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		isStreamVisible = true
		UIApplication.shared.isIdleTimerDisabled = true
		applyKoreanKeyboardSetting()
		if let parent = parent {
			parent.setChildForHomeIndicatorAutoHidden(self)
			parent.setChildViewControllerForPointerLock(workspaceFocused ? self : nil)
		}
		NotificationCenter.default.addObserver(self, selector: #selector(pointerLockMayChange), name: UIPointerLockState.didChangeNotification, object: nil)
		NotificationCenter.default.addObserver(self, selector: #selector(pointerLockMayChange), name: .GCMouseDidConnect, object: nil)
		pointerLockMayChange()
		if workspaceFocused && keyboardVisible {
			becomeFirstResponder()
		}
		view.setNeedsLayout()
		view.layoutIfNeeded()
		if let layout = lastViewportLayout {
			scheduleClientResolution(for: layout.videoFrame.size, scale: displayScale)
			onStreamViewportChanged?(layout.videoFrame)
		}
		reconcilePostureKeyboard()
		// (Pinch-to-zoom is driven manually via touchOverlay; the scroll view's pinch stays off.)
		if workspaceFocused && SettingsHandler.clipboardSync {
			ClipboardSync.shared.start()
		}
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		isStreamVisible = false
		cancelResolution()
		UIApplication.shared.isIdleTimerDisabled = false
		stopHardwareKeyboard()
		flushAllTouches()
		ClipboardSync.shared.stop()
		if let parent = parent {
			parent.setChildForHomeIndicatorAutoHidden(nil)
			parent.setChildViewControllerForPointerLock(nil)
		}
		NotificationCenter.default.removeObserver(self, name: UIPointerLockState.didChangeNotification, object: nil)
		NotificationCenter.default.removeObserver(self, name: .GCMouseDidConnect, object: nil)
	}
	
	
	private var repeatTimer: Timer?
	private var repeatKeyCode: Int = -1
	private var optCmdRemapActive = false
	private var altKeyHeld = false

	// Korean mode and the Caps Lock layer both read physical keys through the router.
	private var usesKeyRouter: Bool { SettingsHandler.koreanKeyboard || SettingsHandler.capsEscapeFn }

	// Called on appear and when stream settings close, so the toggle applies without reconnecting.
	func applyKoreanKeyboardSetting() {
		if workspaceFocused && usesKeyRouter { startHardwareKeyboard() } else { stopHardwareKeyboard() }
	}

	// GameController reports physical keys independently of the iPad text layout.
	// While it is attached, UIKit must not forward the same hardware events again.
	private func startHardwareKeyboard() {
		guard workspaceFocused, usesKeyRouter, keyboardObservers.isEmpty else { return }
		for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
			keyboardObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated {
					guard let self = self else { return }
					self.attachHardwareKeyboard()
				}
			})
		}
		attachHardwareKeyboard()
	}

	private func attachHardwareKeyboard() {
		hardwareKeyboard?.keyboardInput?.keyChangedHandler = nil
		resetKeyState()
		hardwareKeyboard = GCKeyboard.coalesced
		hardwareKeyboard?.handlerQueue = .main
		hardwareKeyboard?.keyboardInput?.keyChangedHandler = { [weak self] _, _, key, pressed in
			MainActor.assumeIsolated {
				guard let self = self, self.streamIsActive, !pressed || !self.keysPaused else { return }
				self.lastHardwareKeyTime = ProcessInfo.processInfo.systemUptime
				self.handleKoreanKey(code: Int(key.rawValue), pressed: pressed)
			}
		}
	}

	private func stopHardwareKeyboard() {
		let wasActive = hardwareKeyboard != nil || !keyboardObservers.isEmpty
		hardwareKeyboard?.keyboardInput?.keyChangedHandler = nil
		hardwareKeyboard = nil
		keyboardObservers.forEach { NotificationCenter.default.removeObserver($0) }
		keyboardObservers.removeAll()
		if wasActive { resetKeyState() }
	}

	private func sendKoreanEvents(_ events: [KoreanKeyboardRouter.Event]) {
		for event in events {
			CParsec.sendKeyboardMessage(keyCode: UInt32(event.code), pressed: event.pressed)
		}
		let nextRepeat = koreanKeyboard.repeatKey ?? -1
		if nextRepeat != repeatKeyCode {
			if nextRepeat >= 0 { startKeyRepeat(keyCode: nextRepeat) }
			else { stopKeyRepeat() }
		}
	}

	private func handleKoreanKey(code: Int, pressed: Bool, spaceShortcut: Bool = false) {
		let events = koreanKeyboard.handle(code: code, pressed: pressed,
			mapBacktick: SettingsHandler.koreanBacktick, spaceShortcut: spaceShortcut,
			capsEscapeFn: SettingsHandler.capsEscapeFn, languageKeys: SettingsHandler.koreanKeyboard)
		sendKoreanEvents(events)
	}

	func toggleKoreanInput() {
		guard streamIsActive else { return }
		sendKoreanEvents(koreanKeyboard.toggle())
	}

	override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		guard streamIsActive, !keysPaused else { return }
		if usesKeyRouter {
			guard hardwareKeyboard?.keyboardInput == nil else { return }
			// UIKit fallback: process modifiers first if several keys arrive together.
			if keysPaused { return }
			let keys = presses.compactMap { $0.key }.sorted { isModifierKey($0.keyCode) && !isModifierKey($1.keyCode) }
			for key in keys {
				let flags = key.modifierFlags.intersection([.shift, .control, .alternate, .command])
				handleKoreanKey(code: key.keyCode.rawValue, pressed: true,
					spaceShortcut: flags == .shift || flags == .control)
			}
			return
		}
		for press in presses {
			guard let key = press.key else { continue }

			if key.keyCode == .keyboardLeftAlt || key.keyCode == .keyboardRightAlt {
				altKeyHeld = true
			}

			if SettingsHandler.optionAsCommand && !isModifierKey(key.keyCode) && (altKeyHeld || key.modifierFlags.contains(.alternate)) {
				if !optCmdRemapActive {
					CParsec.sendKeyboardMessage(keyCode: 226, pressed: false)
					CParsec.sendKeyboardMessage(keyCode: 230, pressed: false)
					CParsec.sendKeyboardMessage(keyCode: 227, pressed: true)
					optCmdRemapActive = true
				}
				let code = KeyCodeTranslators.uiKeyCodeToInt(key: key.keyCode)
				CParsec.sendKeyboardMessage(keyCode: UInt32(code), pressed: true)
				startKeyRepeat(keyCode: code)
				continue
			}

			CParsec.sendKeyboardMessage(event:KeyBoardKeyEvent(input: press.key, isPressBegin: true))

			if !isModifierKey(key.keyCode) {
				startKeyRepeat(keyCode: KeyCodeTranslators.uiKeyCodeToInt(key: key.keyCode))
			}
		}
	}

	override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		guard streamIsActive else { return }
		if usesKeyRouter {
			guard hardwareKeyboard?.keyboardInput == nil else { return }
			for press in presses {
				if let key = press.key { handleKoreanKey(code: key.keyCode.rawValue, pressed: false) }
			}
			return
		}
		for press in presses {
			guard let key = press.key else { continue }

			if optCmdRemapActive {
				if key.keyCode == .keyboardLeftAlt || key.keyCode == .keyboardRightAlt {
					altKeyHeld = false
					CParsec.sendKeyboardMessage(keyCode: 227, pressed: false)
					optCmdRemapActive = false
					continue
				}
				if !isModifierKey(key.keyCode) {
					let code = KeyCodeTranslators.uiKeyCodeToInt(key: key.keyCode)
					CParsec.sendKeyboardMessage(keyCode: UInt32(code), pressed: false)
					if code == repeatKeyCode { stopKeyRepeat() }
					continue
				}
			}

			if key.keyCode == .keyboardLeftAlt || key.keyCode == .keyboardRightAlt {
				altKeyHeld = false
			}

			CParsec.sendKeyboardMessage(event:KeyBoardKeyEvent(input: press.key, isPressBegin: false))

			let code = KeyCodeTranslators.uiKeyCodeToInt(key: key.keyCode)
			if code == repeatKeyCode {
				stopKeyRepeat()
			}
		}
	}

	override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		guard workspaceFocused else { return }
		// iOS sends this instead of pressesEnded when a press is interrupted (e.g. backgrounding
		// mid-hold) — without cleanup the host keeps keys held (stuck paste, stuck modifier).
		CParsec.sendReleaseMessage()
		resetKeyState()
	}

	private func startKeyRepeat(keyCode: Int) {
		stopKeyRepeat()
		repeatKeyCode = keyCode

		repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self = self, self.streamIsActive, !self.keysPaused else { return }
				self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.033, repeats: true) { [weak self] _ in
					MainActor.assumeIsolated {
						guard let self = self, self.streamIsActive, !self.keysPaused else { return }
						CParsec.sendKeyboardMessage(keyCode: UInt32(self.repeatKeyCode), pressed: false)
						CParsec.sendKeyboardMessage(keyCode: UInt32(self.repeatKeyCode), pressed: true)
					}
				}
			}
		}
	}

	private func stopKeyRepeat() {
		repeatTimer?.invalidate()
		repeatTimer = nil
		repeatKeyCode = -1
	}

	func resetKeyState() {
		for event in koreanKeyboard.reset() {
			CParsec.sendKeyboardMessage(keyCode: UInt32(event.code), pressed: false)
		}
		stopKeyRepeat()
		optCmdRemapActive = false
		altKeyHeld = false
	}

	private func isModifierKey(_ keyCode: UIKeyboardHIDUsage) -> Bool {
		switch keyCode {
		case .keyboardLeftControl, .keyboardLeftShift, .keyboardLeftAlt, .keyboardLeftGUI,
			 .keyboardRightControl, .keyboardRightShift, .keyboardRightAlt, .keyboardRightGUI,
			 .keyboardCapsLock:
			return true
		default:
			return false
		}
	}

	@objc func keyboardWillShow(notification: NSNotification) {
		guard streamIsActive, isFirstResponder, let screen = view.window?.screen else { return }
		if let keyboardFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
			if let local = notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool, !local { return }
			keyboardFrameInScreen = keyboardFrame
			let keyboardFrameInView = view.convert(keyboardFrame, from: screen.coordinateSpace)
			if !view.bounds.intersects(keyboardFrameInView) {
				keyboardWillHide(notification: notification)
				return
			}
			let scrollFrameInView = scrollView.convert(scrollView.bounds, to: view)
			let intersection = scrollFrameInView.intersection(keyboardFrameInView)
			let coversBottomEdge = !intersection.isNull && intersection.maxY >= scrollFrameInView.maxY - 1
				&& intersection.width >= scrollFrameInView.width * 0.8
			let height = coversBottomEdge ? intersection.height : 0
			keyboardHeight = height
            keyboardVisible = true
			updateTrackpadControls()

            // Allow scrolling past current bottom to see hidden content
            scrollView.contentInset.bottom = height
			if adaptive && (fullscreen || scrollView.zoomScale > 1) {
				pinnedToKeyboard = false
				scrollView.contentInset.top = 0
				updatePanHandle()
				centerViewportOnCursorPos()
				positionCursorOverlay()
				onKeyboardVisibilityChanged?(true)
				return
			}

			if scrollView.zoomScale <= 1.0, let shift = pictureShiftAboveKeyboard(height - accessoryClearBand) {
				pinnedToKeyboard = true
				updatePanHandle()
				scrollView.contentInset.top = max(0, -shift)
				scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: shift), animated: true)
				onKeyboardVisibilityChanged?(true)
				return
			}
			var baseY = scrollView.contentOffset.y
			if pinnedToKeyboard {
				pinnedToKeyboard = false
				scrollView.contentInset.top = 0
				baseY = 0
			}
			updatePanHandle()
			if height > 0 && SettingsHandler.cursorMode == .direct {
				onKeyboardCoversPicture?()
			}
			if SettingsHandler.cursorMode == .direct {
				let bottomY = max(0, scrollView.contentSize.height - scrollView.bounds.height + height)
				scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: bottomY), animated: true)
				onKeyboardVisibilityChanged?(true)
				return
			}

			// Derive scrolling from the visible cursor and current overlap so repeated
			// keyboard frame notifications cannot accumulate additional movement.
			let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height + height)
			let newOffsetY = min(maxOffsetY, max(0, baseY))
			scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: newOffsetY), animated: false)
			positionCursorOverlay()
			keepCursorAboveKeyboard()
		}
		onKeyboardVisibilityChanged?(true)
	}

	var accessoryClearBand: CGFloat {
		keyboardAccessoriesView?.subviews.first?.frame.minY ?? 0
	}

	func pictureShiftAboveKeyboard(_ keyboard: CGFloat) -> CGFloat? {
		let h = scrollView.bounds.height
		guard keyboard > 0, CParsec.hostWidth > 0, CParsec.hostHeight > 0 else { return nil }
		let picture = min(h, CGFloat(CParsec.hostHeight * CursorPositionHelper.picture().sy))
		guard picture <= h - keyboard else { return nil }
		return keyboard - (h - picture) / 2
	}

	func updatePanHandle() {
		setPanHandleVisible(keyboardCoversPicture && SettingsHandler.cursorMode == .direct)
	}

	func setPanHandleVisible(_ visible: Bool) {
		guard let handle = panHandle else { return }
		handle.isHidden = !visible
		setPanHandleAxes()
		layoutKeyBar()
	}

	func setPanHandleAxes() {
		guard let handle = panHandle, !handle.isHidden else { return }
		let zoomed = scrollView.zoomScale > 1.01
		let label = zoomed ? "Move screen in any direction" : "Move screen up or down"
		guard handle.accessibilityLabel != label else { return }
		handle.image = UIImage(systemName: zoomed ? "arrow.up.and.down.and.arrow.left.and.right" : "arrow.up.and.down")
		handle.accessibilityLabel = label
	}

	func layoutKeyBar() {
		guard let handle = panHandle, let keys = keyScrollView, let bar = keys.superview else { return }
		let inset = bar.safeAreaInsets
		handle.frame.origin.x = 4 + inset.left
		let left = (handle.isHidden ? 8 : 48) + inset.left
		keys.frame = CGRect(x: left, y: 0, width: bar.bounds.width - 72 - left - inset.right, height: 44)
		keyBarDone?.frame.origin.x = bar.bounds.width - 70 - inset.right
	}

	@objc func handlePanHandle(_ gesture: UIPanGestureRecognizer) {
		if gesture.state == .began {
			panStartOffset = scrollView.contentOffset
		}
		let t = gesture.translation(in: view)
		if adaptive {
			let target = CGPoint(x: panStartOffset.x - t.x, y: panStartOffset.y - t.y)
			scrollView.setContentOffset(clampedDesktopOffset(target), animated: false)
			positionCursorOverlay()
			return
		}
		let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
		let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
		let x = min(max(0, panStartOffset.x - t.x), maxX)
		let y = min(max(-scrollView.contentInset.top, panStartOffset.y - t.y), maxY)
		scrollView.setContentOffset(CGPoint(x: x, y: y), animated: false)
		positionCursorOverlay()
	}

	@objc func handlePanHandleDoubleTap(_ gesture: UITapGestureRecognizer) {
		if adaptive {
			let upper = clampedDesktopOffset(CGPoint(x: scrollView.contentOffset.x, y: -.greatestFiniteMagnitude))
			let lower = clampedDesktopOffset(CGPoint(x: scrollView.contentOffset.x, y: .greatestFiniteMagnitude))
			let target = scrollView.contentOffset.y < (upper.y + lower.y) / 2 ? lower : upper
			scrollView.setContentOffset(target, animated: true)
			return
		}
		let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
		let y: CGFloat = scrollView.contentOffset.y < maxY / 2 ? maxY : 0
		scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: true)
	}

	@objc func keyboardWillHide(notification: NSNotification) {
		guard workspaceFocused, isStreamVisible, keyboardVisible else { return }
		postureKeyboardPolicy.userRequestedVisibility(false)
		clearKeyboardPresentation()
	}

	private func clearKeyboardPresentation() {
		let shownHeight = keyboardHeight
		keyboardFrameInScreen = nil
		keyboardHeight = 0.0
        keyboardVisible = false
		updateTrackpadControls()
		guard scrollView != nil else { return }
		setPanHandleVisible(false)
		if adaptive {
			pinnedToKeyboard = false
			scrollView.contentInset = .zero
			scrollView.setContentOffset(clampedDesktopOffset(scrollView.contentOffset), animated: false)
			positionCursorOverlay()
			onKeyboardVisibilityChanged?(false)
			return
		}
		if pinnedToKeyboard {
			pinnedToKeyboard = false
			scrollView.contentInset = .zero
			scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: 0), animated: true)
			onKeyboardVisibilityChanged?(false)
			return
		}

        // Restore inset
        scrollView.contentInset.bottom = 0

        // Transform cleanup (just in case)
        view.transform = .identity

        // Automatic scroll down in landscape mode (reverse of show)
        if scrollView.bounds.width > scrollView.bounds.height {
             // We subtract, but clamp to 0 (or valid range)
			let newOffsetY = max(0, scrollView.contentOffset.y - shownHeight)
             // Or maybe just clamp to valid range without forcing a subtract?
             // User said "bajar la altura", implying a reverse scroll.
             scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: newOffsetY), animated: true)
        }
		onKeyboardVisibilityChanged?(false)
	}

}

extension ParsecViewController: UIGestureRecognizerDelegate {

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
		return true
	}

	// the delay stops a direct mode swipe from clicking at the edge first
	private func addMenuEdgeSwipe(_ edge: UIRectEdge) -> UIScreenEdgePanGestureRecognizer {
		let edgeSwipe = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleMenuEdgeSwipe(_:)))
		edgeSwipe.edges = edge
		edgeSwipe.maximumNumberOfTouches = 1
		edgeSwipe.allowedTouchTypes = [0]
		edgeSwipe.delaysTouchesBegan = true
		edgeSwipe.isEnabled = false
		view.addGestureRecognizer(edgeSwipe)
		return edgeSwipe
	}

	// left brings back a hidden menu button, slide over owns the right edge
	func updateMenuEdgeSwipe(menuHidden: Bool) {
		menuEdgeSwipe?.isEnabled = menuHidden || SettingsHandler.menuSwipeEdge == .left
		menuEdgeSwipeRight?.isEnabled = SettingsHandler.menuSwipeEdge == .right
	}

	// switching it off mid swipe would hand the held touch to the stream
	@objc private func handleMenuEdgeSwipe(_ gestureRecognizer: UIScreenEdgePanGestureRecognizer) {
		switch gestureRecognizer.state {
		case .began:
			flushAllTouches()
			onMenuEdgeSwipe?()
		case .ended, .cancelled, .failed:
			updateMenuEdgeSwipe(menuHidden: false)
		default:
			break
		}
	}

	@objc func handlePinchGesture(_ gestureRecognizer: UIPinchGestureRecognizer) {
		// Pinch is handled by UIScrollView
	}

	// MARK: - Manual touch handling (ParsecTouchInputDelegate)
	// touchOverlay delivers raw touches here. One finger drives the mouse cursor; two fingers are
	// classified once per gesture into either pinch-zoom or host scroll-wheel (never both), so the
	// gestures never fight. No UIScrollView gesture recognizer is in the loop.

	func parsecTouchesUpdated(_ touches: Set<UITouch>, moved: Bool) {
		guard streamIsActive, lastViewportLayout != nil else { return }
		let oldCount = activeTouches.count
		suppressedTouches.formIntersection(touches)
		let touches = touches.filter { touch in
			// Keep captured touches while they move across a pane edge, but accept new
			// touches only inside the stream or the tabletop input pane.
			!suppressedTouches.contains(touch) && (activeTouches.contains(touch) ||
				(touch.phase == .began && touch.view === touchOverlay && touchIsInInputRegion(touch.location(in: view))))
		}
		// Rebuild from the event each time (keeping order) so a cancelled touch can't leave a stale one.
		var ordered = activeTouches.filter { touches.contains($0) }
		for t in touches where !ordered.contains(t) {
			ordered.append(t)
			touchOrigins[t] = t.location(in: view)
		}
		// Sweep a ghost (an OS-dropped lift lingering as .stationary) only while another finger actively
		// moves - a resting or just-tapped finger is never swept, so taps and held fingers stay safe.
		var sweptGhost = false
		if ordered.count >= 2 && !clickHoldActive,
		   let newest = ordered.max(by: { $0.timestamp < $1.timestamp }) {
			let origin = touchOrigins[newest] ?? newest.location(in: view)
			let here = newest.location(in: view)
			if hypot(here.x - origin.x, here.y - origin.y) > staleMoveSlop {
				let fresh = ordered.filter { newest.timestamp - $0.timestamp < staleTouchThreshold }
				if fresh.count < ordered.count { ordered = fresh; sweptGhost = true }
			}
		}
		activeTouches = ordered
		touchOrigins = touchOrigins.filter { activeTouches.contains($0.key) }
		if sweptGhost && activeTouches.count == 1 {
			// Recover the surviving finger as a live cursor instead of inert two-finger residual.
			stopMomentum()
			twoFingerResidual = false
			twoFingerMode = .undecided
			startCursor()
		} else if activeTouches.count != oldCount {
			handleTouchCountChange(old: oldCount, new: activeTouches.count)
		}
		if moved { handleActiveTouchesMoved() }
	}

	private func handleTouchCountChange(old: Int, new: Int) {
		edgeScrollActive = false
		if old == 0, new > 0 {
			tabletopTouchpadGesture = activeTouches.first.map {
				lastViewportLayout?.trackpadFrame?.contains($0.location(in: view)) == true
			} ?? false
		}
		if new > old { stopMomentum() }   // any new finger cancels an in-progress glide
		if new == 0 {
			let flingCursor = (old == 1) && isDragging && !twoFingerResidual && !clickHoldActive && !suppressSingleFingerTap
			let flingScroll = (old >= 2) && (twoFingerMode == .scroll)
			releaseClickHoldIfNeeded()   // defensive: the left button must never stay stuck down
			endCursorIfNeeded()
			isDragging = false
			twoFingerResidual = false
			twoFingerMode = .undecided
			if flingCursor { startCursorMomentum() }
			if flingScroll { startScrollMomentum() }
		} else if new == 1 {
			if old >= 2 {
				// Leftover finger after a two-finger gesture: stay inert until full lift so it
				// doesn't jump the cursor.
				if twoFingerMode == .scroll { startScrollMomentum() }
				twoFingerResidual = true
				twoFingerMode = .undecided
			} else if old == 0 {
				startCursor()
			}
		} else if new >= 2 {
			lastTapTime = nil
			tapDragCandidate = false
			suppressSingleFingerTap = true
			releaseClickHoldIfNeeded()   // can't keep the button held during a two-finger gesture
			if isDragging { endCursorIfNeeded(); isDragging = false }
			beginTwoFinger()
		}
	}

	private func beginClickHold() {
		guard !clickHoldActive else { return }
		stopMomentum()
		suppressSingleFingerTap = true
		lastTapTime = nil
		clickHoldActive = true
		CParsec.sendMouseClickMessage(ParsecMouseButton.init(rawValue: 1), true)
	}

	private func releaseClickHoldIfNeeded() {
		tapDragCandidate = false
		tapDragActive = false
		if clickHoldActive {
			CParsec.sendMouseClickMessage(ParsecMouseButton.init(rawValue: 1), false)
			clickHoldActive = false
		}
	}

	@objc private func appWillResignActive(_ notification: Notification) {
		guard let scene = notification.object as? UIScene, scene === view.window?.windowScene else { return }
		cancelResolution()
		flushAllTouches()
		// Hardware key-ups are dropped while inactive, so release routed keys now.
		if usesKeyRouter { resetKeyState() }
	}

	// Drop all touch state and release any held button so nothing sticks when backgrounded.
	private func flushAllTouches() {
		twoFingerDidMove = true
		suppressedTouches.formUnion(activeTouches)
		stopMomentum()
		releaseClickHoldIfNeeded()
		endCursorIfNeeded()
		isDragging = false
		twoFingerResidual = false
		twoFingerMode = .undecided
		activeTouches = []
		touchOrigins = [:]
		lastTapTime = nil
		suppressSingleFingerTap = true
	}

	func parsecTouchesCancelled() { flushAllTouches() }

	private func startCursor() {
		isDragging = true
		twoFingerResidual = false
		cursorDidMoveThisTouch = false
		singleTouchStartScreen = activeTouches.first?.location(in: view) ?? .zero
		suppressSingleFingerTap = false
		// Only a real preceding click arms the second touch. A second stationary tap
		// still clicks normally; movement turns it into a held-button drag.
		tapDragCandidate = SettingsHandler.tapToDrag && usesTouchpadInput && lastTapTime.map {
			CACurrentMediaTime() - $0 <= tapDragInterval
				&& hypot(singleTouchStartScreen.x - lastTapScreen.x,
						 singleTouchStartScreen.y - lastTapScreen.y) <= tapDragRadius
		} == true
		lastTapTime = nil
		if !usesTouchpadInput {
			if let t = activeTouches.first {
				cursorContentPos = edgeAssisted(clampToContent(contentView.convert(t.location(in: view), from: view)), moving: nil)
				CParsec.sendMousePosition(Int32(cursorContentPos.x), Int32(cursorContentPos.y))
				positionCursorOverlay()
			}
			CParsec.sendMouseClickMessage(ParsecMouseButton.init(rawValue: 1), true)
			directTouchButtonDown = true
		}
	}

	private func endCursorIfNeeded() {
		if directTouchButtonDown {
			CParsec.sendMouseClickMessage(ParsecMouseButton.init(rawValue: 1), false)
			directTouchButtonDown = false
		}
	}

	private func beginTwoFinger() {
		twoFingerMode = .undecided
		twoFingerDidMove = false
		accumulatedScrollY = 0.0
		let d = twoFingerDistanceAndMidpoint()
		startPinchDistance = d.distance
		lastPinchDistance = d.distance
		startTwoFingerMidpoint = d.midpoint
		lastTwoFingerMidpoint = d.midpoint
	}

	private func twoFingerDistanceAndMidpoint() -> (distance: CGFloat, midpoint: CGPoint) {
		let pts = activeTouches.prefix(2).map { $0.location(in: view) }
		guard pts.count == 2 else { return (0, pts.first ?? .zero) }
		let dx = pts[1].x - pts[0].x
		let dy = pts[1].y - pts[0].y
		let mid = CGPoint(x: (pts[0].x + pts[1].x) / 2, y: (pts[0].y + pts[1].y) / 2)
		return (hypot(dx, dy), mid)
	}

	private func handleActiveTouchesMoved() {
		if (isDragging || clickHoldActive), !twoFingerResidual, activeTouches.count == 1, let t = activeTouches.first {
			moveCursor(with: t)
		} else if activeTouches.count >= 2 {
			handleTwoFinger()
		}
	}

	private func moveCursor(with t: UITouch) {
		let zoom = scrollView.zoomScale
		let loc = t.location(in: view)
		let prev = t.previousLocation(in: view)
		if hypot(loc.x - singleTouchStartScreen.x, loc.y - singleTouchStartScreen.y) > tapMoveSlop {
			cursorDidMoveThisTouch = true
			if tapDragCandidate && usesTouchpadInput {
				tapDragCandidate = false
				tapDragActive = true
				beginClickHold() // button-down must precede the first drag movement
			}
		}

		if CParsec.mouseInfo.mousePositionRelative {
			// Host has captured the pointer (e.g. a game): send true relative motion instead.
			let s = CGFloat(mouseSensitivity) / zoom
			CParsec.sendMouseDelta(Int32((loc.x - prev.x) * s), Int32((loc.y - prev.y) * s))
			return
		}

		if !usesTouchpadInput {
			cursorContentPos = edgeAssisted(clampToContent(contentView.convert(loc, from: view)), moving: nil)
		} else {
			// Relative finger movement, predicted locally; sensitivity scales down with zoom so the
			// cursor tracks the visible finger.
			let s = CGFloat(mouseSensitivity) / zoom
			let dcx = (loc.x - prev.x) * s
			let dcy = (loc.y - prev.y) * s
			cursorContentPos = edgeAssisted(clampToContent(CGPoint(x: cursorContentPos.x + dcx, y: cursorContentPos.y + dcy)), moving: CGPoint(x: dcx, y: dcy))
			// Smoothed velocity so a quick flick keeps gliding after the finger lifts.
			let now = CACurrentMediaTime()
			let dt = CGFloat(now - lastCursorMoveTime)
			if dt > 0.0005 && dt < 0.1 {
				cursorVelocity = CGPoint(x: cursorVelocity.x * 0.4 + (dcx / dt) * 0.6,
										 y: cursorVelocity.y * 0.4 + (dcy / dt) * 0.6)
			}
			lastCursorMoveTime = now
		}
		// Command the host to the ABSOLUTE predicted position (not a delta) so the host cursor can't
		// crawl behind network round-trips - clicks always land where the cursor is drawn.
		CParsec.sendMousePosition(Int32(cursorContentPos.x), Int32(cursorContentPos.y))
		if !usesTouchpadInput {
			edgeScrollPoint = loc
			if cursorDidMoveThisTouch && edgeScrollVelocity(at: loc) != .zero {
				if !edgeScrollActive { edgeScrollLastTick = 0 }
				edgeScrollActive = true
				ensureMomentumLink()
			}
		} else {
			centerViewportOnCursorPos()
			positionCursorOverlay()
			keepCursorAboveKeyboard()
		}
		positionCursorOverlay()
	}

	private func handleTwoFinger() {
		let d = twoFingerDistanceAndMidpoint()
		if twoFingerMode == .undecided {
			let distDelta = abs(d.distance - startPinchDistance)
			let midDelta = hypot(d.midpoint.x - startTwoFingerMidpoint.x, d.midpoint.y - startTwoFingerMidpoint.y)
			let deadZone: CGFloat = 12.0
			if distDelta > deadZone || midDelta > deadZone {
				twoFingerMode = (distDelta > midDelta && zoomEnabled) ? .zoom : .scroll
				twoFingerDidMove = true
			}
		}
		switch twoFingerMode {
		case .zoom:
			if lastPinchDistance > 0 {
				applyZoom(to: scrollView.zoomScale * (d.distance / lastPinchDistance), anchorInView: d.midpoint)
			}
		case .scroll:
			let deltaY = Float(d.midpoint.y - lastTwoFingerMidpoint.y)
			let direction: Float = SettingsHandler.reverseScrollDirection ? -1.0 : 1.0
			let contribution = deltaY * scrollWheelSpeed * direction
			accumulatedScrollY += contribution
			let intScrollY = Int32(accumulatedScrollY)
			if intScrollY != 0 {
				CParsec.sendWheelMsg(x: 0, y: intScrollY)
				accumulatedScrollY -= Float(intScrollY)
			}
			// Track scroll velocity for a little post-flick momentum.
			let snow = CACurrentMediaTime()
			let sdt = Float(snow - lastScrollMoveTime)
			if sdt > 0.0005 && sdt < 0.1 {
				scrollVelocity = scrollVelocity * 0.4 + (contribution / sdt) * 0.6
			}
			lastScrollMoveTime = snow
		case .undecided:
			break
		}
		lastPinchDistance = d.distance
		lastTwoFingerMidpoint = d.midpoint
	}

	private func startCursorMomentum() {
		guard !clickHoldActive, SettingsHandler.cursorMomentum, usesTouchpadInput, !CParsec.mouseInfo.mousePositionRelative else { return }
		guard CACurrentMediaTime() - lastCursorMoveTime < 0.06 else { return }   // finger was still moving at release
		guard hypot(cursorVelocity.x, cursorVelocity.y) > flingMinSpeed else { return }
		// Less glide when zoomed out: at 1x the cursor crosses the screen instead of panning the view.
		let glideScale = min(1.0, 0.3 + 0.7 * (scrollView.zoomScale - 1.0))
		cursorVelocity.x *= glideScale
		cursorVelocity.y *= glideScale
		cursorMomentumActive = true
		ensureMomentumLink()
	}

	private func startScrollMomentum() {
		guard CACurrentMediaTime() - lastScrollMoveTime < 0.06 else { return }
		guard abs(scrollVelocity) > scrollStartSpeed else { return }
		scrollMomentumActive = true
		ensureMomentumLink()
	}

	private func ensureMomentumLink() {
		if momentumLink == nil {
			let link = CADisplayLink(target: self, selector: #selector(momentumTick(_:)))
			link.add(to: .main, forMode: .common)
			momentumLink = link
		}
	}

	func stopMomentum() {
		cursorMomentumActive = false
		scrollMomentumActive = false
		edgeScrollActive = false
		cursorVelocity = .zero
		scrollVelocity = 0
		momentumLink?.invalidate()
		momentumLink = nil
	}

	@objc func momentumTick(_ link: CADisplayLink) {
		let dt = CGFloat(link.targetTimestamp - link.timestamp)
		if dt <= 0 { return }
		var stillActive = false

		// Stop an existing cursor glide too if the setting changes mid-flight.
		if !SettingsHandler.cursorMomentum || clickHoldActive {
			cursorMomentumActive = false
			cursorVelocity = .zero
		}
		if cursorMomentumActive {
			let decay = CGFloat(pow(cursorDecayPerSec, Double(dt)))
			cursorVelocity.x *= decay
			cursorVelocity.y *= decay
			let before = cursorContentPos
			cursorContentPos = edgeAssisted(clampToContent(CGPoint(x: cursorContentPos.x + cursorVelocity.x * dt,
													  y: cursorContentPos.y + cursorVelocity.y * dt)), moving: cursorVelocity)
			if !CParsec.mouseInfo.mousePositionRelative {
				CParsec.sendMousePosition(Int32(cursorContentPos.x), Int32(cursorContentPos.y))
			}
			centerViewportOnCursorPos()
			positionCursorOverlay()
			let stalled = abs(cursorContentPos.x - before.x) < 0.05 && abs(cursorContentPos.y - before.y) < 0.05
			if hypot(cursorVelocity.x, cursorVelocity.y) < cursorStopSpeed || stalled {
				cursorMomentumActive = false
			} else {
				stillActive = true
			}
		}

		if scrollMomentumActive {
			scrollVelocity *= Float(pow(scrollDecayPerSec, Double(dt)))
			accumulatedScrollY += scrollVelocity * Float(dt)
			let i = Int32(accumulatedScrollY)
			if i != 0 {
				CParsec.sendWheelMsg(x: 0, y: i)
				accumulatedScrollY -= Float(i)
			}
			if abs(scrollVelocity) < scrollStopSpeed {
				scrollMomentumActive = false
			} else {
				stillActive = true
			}
		}

		if edgeScrollActive {
			let elapsed = edgeScrollLastTick > 0 ? min(CGFloat(link.timestamp - edgeScrollLastTick), 0.1) : dt
			edgeScrollLastTick = link.timestamp
			if stepEdgeScroll(elapsed) {
				stillActive = true
			} else {
				edgeScrollActive = false
			}
		}

		if !stillActive { stopMomentum() }
	}

	// Manually zoom the scroll view around a screen-space anchor (the pinch midpoint), keeping the
	// content point under the anchor fixed. Replaces the scroll view's own pinch recognizer.
	private func applyZoom(to targetScale: CGFloat, anchorInView anchor: CGPoint) {
		let oldZoom = scrollView.zoomScale
		let newZoom = min(max(targetScale, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
		guard abs(newZoom - oldZoom) > 0.0001 else { return }
		if adaptive {
			relativeDesktopZoom = newZoom / desktopBaseZoom
			scrollView.zoomScale = newZoom
			if pinnedToKeyboard {
				pinnedToKeyboard = false
				scrollView.contentInset.top = 0
			}
			setPanHandleAxes()
			updatePanHandle()
			centerViewportOnCursorPos()
			positionCursorOverlay()
			updateRenderScale()
			return
		}
		let off = scrollView.contentOffset
		let localAnchor = tabletopTouchpadGesture
			? CGPoint(x: scrollView.bounds.width / 2, y: scrollView.bounds.height / 2)
			: CGPoint(x: anchor.x - scrollView.frame.minX, y: anchor.y - scrollView.frame.minY)
		let contentX = (localAnchor.x + off.x) / oldZoom
		let contentY = (localAnchor.y + off.y) / oldZoom
		scrollView.zoomScale = newZoom
		setPanHandleAxes()
		if pinnedToKeyboard {
			pinnedToKeyboard = false
			scrollView.contentInset.top = 0
			updatePanHandle()
		}
		var newOff = CGPoint(x: contentX * newZoom - localAnchor.x, y: contentY * newZoom - localAnchor.y)
		let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
		let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
		newOff.x = min(max(0, newOff.x), maxX)
		newOff.y = min(max(0, newOff.y), maxY)
		scrollView.setContentOffset(newOff, animated: false)
		// Park the cursor at the viewport centre after zooming so a later drag doesn't snap the view.
		let bottomInset = keyboardVisible ? keyboardHeight : 0.0
		let centerX = (scrollView.bounds.width / 2 + scrollView.contentOffset.x) / newZoom
		let centerY = ((scrollView.bounds.height - bottomInset) / 2 + scrollView.contentOffset.y) / newZoom
		cursorContentPos = clampToContent(CGPoint(x: centerX, y: centerY))
		if !CParsec.mouseInfo.mousePositionRelative {
			CParsec.sendMousePosition(Int32(cursorContentPos.x), Int32(cursorContentPos.y))
		}
		positionCursorOverlay()
	}

	@objc private func pointerLockMayChange() {
		DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.checkPointerLock() }
	}

	private func checkPointerLock() {
		guard workspaceFocused, !pointerHintShown, GCMouse.current != nil,
			  let scene = view.window?.windowScene, scene.activationState == .foregroundActive,
			  view.window?.rootViewController?.presentedViewController == nil,
			  scene.pointerLockState?.isLocked != true else { return }
		pointerHintShown = true
		appNote("[input] mouse connected, pointer not locked")
		onPointerNotCaptured?()
	}

	private func touchIsInInputRegion(_ point: CGPoint) -> Bool {
		guard let layout = lastViewportLayout else { return view.bounds.contains(point) }
		return layout.videoFrame.contains(point) || layout.trackpadFrame?.contains(point) == true
	}

	private func sendTouchTap(button: UInt32) {
		let button = ParsecMouseButton(rawValue: button)
		CParsec.sendMouseClickMessage(button, true)
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { CParsec.sendMouseClickMessage(button, false) }
	}

	private func clampToContent(_ p: CGPoint) -> CGPoint {
		let w = contentView.bounds.width
		let h = contentView.bounds.height
		return CGPoint(x: min(max(0, p.x), w), y: min(max(0, p.y), h))
	}

	private func edgeAssisted(_ p: CGPoint, moving d: CGPoint?) -> CGPoint {
		let pic = CursorPositionHelper.picture()
		let left = max(CGFloat(pic.x), 0)
		let top = max(CGFloat(pic.y), 0)
		let right = min((CGFloat(pic.x) + CGFloat(CParsec.hostWidth * pic.sx)).rounded(.up), contentView.bounds.width)
		let bottom = min((CGFloat(pic.y) + CGFloat(CParsec.hostHeight * pic.sy)).rounded(.up), contentView.bounds.height)
		let reach = 12 / max(scrollView.zoomScale, 1)
		var q = p
		if q.x < left + reach && (d?.x ?? -1) < 0 { q.x = left } else if q.x > right - reach && (d?.x ?? 1) > 0 { q.x = right }
		if q.y < top + reach && (d?.y ?? -1) < 0 { q.y = top } else if q.y > bottom - reach && (d?.y ?? 1) > 0 { q.y = bottom }
		return q
	}

	// Places the cursor overlay at the cursor's content position projected into screen space,
	// drawn at full Cursor Scale (no zoom division) so it stays crisp and constant-sized.
	func positionCursorOverlay() {
		guard let u = u else { return }
		let position = contentView.convert(cursorContentPos, to: u.superview)
		let screenX = position.x
		let screenY = position.y
		let cs = CGFloat(SettingsHandler.cursorScale)
		let hotX = CGFloat(CParsec.mouseInfo.cursorHotX) * cs
		let hotY = CGFloat(CParsec.mouseInfo.cursorHotY) * cs
		let w = CGFloat(CParsec.mouseInfo.cursorWidth) * cs
		let h = CGFloat(CParsec.mouseInfo.cursorHeight) * cs
		u.frame = CGRect(x: screenX - hotX, y: screenY - hotY, width: w, height: h)
	}

	@objc func handleSingleFingerTap(_ gestureRecognizer: UITapGestureRecognizer) {
		// Only click if the finger stayed put; a moved finger was a cursor nudge, not a tap.
		if cursorDidMoveThisTouch || suppressSingleFingerTap || clickHoldActive { return }
		if !usesTouchpadInput { return }
		guard streamIsActive, touchIsInInputRegion(gestureRecognizer.location(in: view)) else { return }
		sendTouchTap(button: 1)
		lastTapTime = CACurrentMediaTime()
		lastTapScreen = gestureRecognizer.location(in: view)
	}

	@objc func handleTwoFingerTap(_ gestureRecognizer: UITapGestureRecognizer) {
		// A two-finger TAP is a right click; if the fingers moved (pinch/scroll) it wasn't a tap.
		if twoFingerDidMove { return }
		// dont leak a right-click to the host while backgrounding (app switch) or after a disconnect
		guard streamIsActive else { return }

		let location: CGPoint
		switch SettingsHandler.rightClickPosition {
		case .firstFinger:
			location = gestureRecognizer.location(ofTouch: 0, in: gestureRecognizer.view)
			case .secondFinger:
			location = gestureRecognizer.location(ofTouch: 1, in: gestureRecognizer.view)
		default:
			location = gestureRecognizer.location(in: gestureRecognizer.view)
		}

		guard touchIsInInputRegion(location) else { return }
		if tabletopTouchpadGesture {
			sendTouchTap(button: 3)
		} else {
			let adjustedLocation = clampToContent(contentView.convert(location, from: view))
			touchController.onTap(typeOfTap: 3, location: adjustedLocation)
		}
	}

	@objc func handleThreeFinderTap(_ gestureRecognizer: UITapGestureRecognizer) {
		setKeyboardVisible(!keyboardVisible)
	}

	@objc func handleLongPress(_ gestureRecognizer: UIGestureRecognizer) {
		if !usesTouchpadInput { return }
		switch gestureRecognizer.state {
		case .began:
			// Click-and-hold (file drag): hold the left button; the overlay keeps moving the cursor.
			guard activeTouches.count == 1, !twoFingerResidual else { return }
			beginClickHold()
		case .ended, .cancelled, .failed:
			// A long-press recognizer can fail when a quick tap-drag moves beyond
			// its slop. Only the raw touch lift/cancel owns that drag's release.
			if !tapDragActive && clickHoldActive { releaseClickHoldIfNeeded() }
		default:
			break
		}
	}

    // UIScrollViewDelegate
	func viewForZooming(in scrollView: UIScrollView) -> UIView? {
		return contentView
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		positionCursorOverlay()
	}

	func scrollViewDidZoom(_ scrollView: UIScrollView) {
		// Centering is handled on cursor movement (updateImage) and at the end of a pinch.
	}

	func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
		centerViewportOnCursorPos()
	}

	func keepCursorAboveKeyboard() {
		guard scrollView.zoomScale <= 1.0, keyboardVisible, scrollView.contentInset.bottom > 0, !pinnedToKeyboard,
			  usesTouchpadInput, let cursor = u, !cursor.isHidden else { return }
		let visibleBottom = scrollView.bounds.height - keyboardHeight
		let margin = min(50, max(0, (visibleBottom - cursor.frame.height) / 2 - 1))
		let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
		var target = scrollView.contentOffset.y
		if cursor.frame.maxY > visibleBottom - margin {
			target += cursor.frame.maxY - (visibleBottom - margin)
		} else if cursor.frame.minY < margin {
			target -= margin - cursor.frame.minY
		}
		target = min(max(0, target), maxOffsetY)
		guard target != scrollView.contentOffset.y else { return }
		scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: false)
		positionCursorOverlay()
	}

	// Slides the viewport so the host cursor stays centered on screen while zoomed in,
	// clamped so the cursor can still reach the true edges of the host screen.
	func centerViewportOnCursorPos() {
		guard scrollView.zoomScale > 1.0 || (adaptive && fullscreen) else { return }
		let zoom = scrollView.zoomScale
		let bottomInset = keyboardVisible ? keyboardHeight : 0.0
		let visibleWidth = scrollView.bounds.width
		let visibleHeight = scrollView.bounds.height - bottomInset
		let cursorX = cursorContentPos.x * zoom
		let cursorY = cursorContentPos.y * zoom
		var targetX = cursorX - visibleWidth / 2
		var targetY = cursorY - visibleHeight / 2
		if adaptive {
			scrollView.setContentOffset(clampedDesktopOffset(CGPoint(x: targetX, y: targetY)), animated: false)
			return
		}
		let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
		let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height + bottomInset)
		targetX = min(max(0, targetX), maxX)
		targetY = min(max(0, targetY), maxY)
		scrollView.setContentOffset(CGPoint(x: targetX, y: targetY), animated: false)
	}

	private func edgeScrollVelocity(at p: CGPoint) -> CGPoint {
		guard scrollView.zoomScale > 1.0 else { return .zero }
		let local = CGPoint(x: p.x - scrollView.frame.minX, y: p.y - scrollView.frame.minY)
		let visibleHeight = scrollView.bounds.height - (keyboardVisible ? keyboardHeight : 0.0)
		func axis(_ v: CGFloat, _ length: CGFloat) -> CGFloat {
			if v < edgeScrollMargin {
				return -min(1, (edgeScrollMargin - v) / edgeScrollMargin) * edgeScrollMaxSpeed
			}
			if v > length - edgeScrollMargin {
				return min(1, (v - (length - edgeScrollMargin)) / edgeScrollMargin) * edgeScrollMaxSpeed
			}
			return 0
		}
		return CGPoint(x: axis(local.x, scrollView.bounds.width), y: axis(local.y, visibleHeight))
	}

	private func stepEdgeScroll(_ dt: CGFloat) -> Bool {
		let v = edgeScrollVelocity(at: edgeScrollPoint)
		guard v != .zero, !CParsec.mouseInfo.mousePositionRelative else { return false }
		let bottomInset = keyboardVisible ? keyboardHeight : 0.0
		let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
		let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height + bottomInset)
		let off = scrollView.contentOffset
		let target = CGPoint(x: off.x + v.x * dt, y: off.y + v.y * dt)
		let next = adaptive ? clampedDesktopOffset(target) : CGPoint(x: min(max(0, target.x), maxX), y: min(max(0, target.y), maxY))
		guard next != off else { return false }
		scrollView.setContentOffset(next, animated: false)
		cursorContentPos = edgeAssisted(clampToContent(contentView.convert(edgeScrollPoint, from: view)), moving: nil)
		CParsec.sendMousePosition(Int32(cursorContentPos.x), Int32(cursorContentPos.y))
		positionCursorOverlay()
		return true
	}

	func setFullscreen(_ value: Bool) {
		guard adaptive, value != fullscreen else { return }
		fullscreen = value
		AdaptiveDisplay.setFullscreen(value, fullscreenHostID)
		relativeDesktopZoom = 1
		applyAdaptiveDesktopZoom()
		if keyboardVisible, let keyboardFrame = keyboardFrameInScreen {
			keyboardWillShow(notification: NSNotification(name: UIResponder.keyboardWillChangeFrameNotification,
				object: nil, userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboardFrame)]))
		}
	}

	private func applyAdaptiveDesktopZoom() {
		guard adaptive, let scrollView = scrollView, contentView != nil,
			scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
		let decoded = CGSize(width: CGFloat(CParsec.hostWidth), height: CGFloat(CParsec.hostHeight))
		decodedDesktopSize = decoded
		desktopBaseZoom = fullscreen ? StreamViewport.fillScale(host: decoded, viewport: scrollView.bounds.size) : 1
		// The fill factor is independent of the user's additional pinch magnification.
		scrollView.minimumZoomScale = 1
		scrollView.maximumZoomScale = desktopBaseZoom * 5
		scrollView.minimumZoomScale = desktopBaseZoom
		scrollView.setZoomScale(desktopBaseZoom * relativeDesktopZoom, animated: false)
		if fullscreen || scrollView.zoomScale > 1 {
			pinnedToKeyboard = false
			scrollView.contentInset.top = 0
			centerViewportOnCursorPos()
		} else {
			scrollView.setContentOffset(clampedDesktopOffset(.zero), animated: false)
		}
		setPanHandleAxes()
		updatePanHandle()
		positionCursorOverlay()
		updateRenderScale()
	}

	private func clampedDesktopOffset(_ point: CGPoint) -> CGPoint {
		let host = CGSize(width: CGFloat(CParsec.hostWidth), height: CGFloat(CParsec.hostHeight))
		let size = contentView.bounds.size
		guard host.width > 0, host.height > 0, size.width > 0, size.height > 0 else { return .zero }
		let fit = min(size.width / host.width, size.height / host.height)
		let picture = CGRect(x: (size.width - host.width * fit) / 2,
			y: (size.height - host.height * fit) / 2, width: host.width * fit, height: host.height * fit)
		let zoom = scrollView.zoomScale
		let visibleHeight = max(1, scrollView.bounds.height - (keyboardVisible ? keyboardHeight : 0))
		func offset(_ value: CGFloat, start: CGFloat, length: CGFloat, visible: CGFloat) -> CGFloat {
			let minimum = start * zoom
			let maximum = (start + length) * zoom - visible
			if maximum < minimum { return (minimum + maximum) / 2 }
			return min(maximum, max(minimum, value))
		}
		return CGPoint(x: offset(point.x, start: picture.minX, length: picture.width, visible: scrollView.bounds.width),
			y: offset(point.y, start: picture.minY, length: picture.height, visible: visibleHeight))
	}

	func setDesktopFill(_ fill: Bool) {
		if adaptive { setFullscreen(fill); return }
		guard let scrollView = scrollView else { return }
		let size = scrollView.bounds.size
		let host = CGSize(width: CGFloat(CParsec.hostWidth), height: CGFloat(CParsec.hostHeight))
		let scale = fill ? min(scrollView.maximumZoomScale, StreamViewport.fillScale(host: host, viewport: size)) : 1
		scrollView.setZoomScale(scale, animated: false)
		scrollView.setContentOffset(CGPoint(x: size.width * (scale - 1) / 2, y: size.height * (scale - 1) / 2), animated: false)
		positionCursorOverlay()
		updateRenderScale()
	}

	func setZoomEnabled(_ enabled: Bool) {
		// Pinch is driven manually in touchOverlay; just gate it with this flag.
		zoomEnabled = adaptive || enabled
		if adaptive { return }
		guard !enabled, scrollView.zoomScale > 1.0 else { return }
		UIView.animate(withDuration: 0.25, animations: {
			self.scrollView.zoomScale = 1.0
			self.scrollView.contentOffset = .zero
		}, completion: { _ in
			self.positionCursorOverlay()
		})
	}

}

extension ParsecViewController: UIPointerInteractionDelegate {
	func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
		return workspaceFocused ? UIPointerStyle.hidden() : nil
	}

	func pointerInteraction(_ inter: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion) -> UIPointerRegion? {
		let loc = request.location
		if let iv = view!.hitTest(loc, with: nil) {
			let rect = view!.convert(iv.bounds, from: iv)
			let region = UIPointerRegion(rect: rect, identifier: iv.tag)
			return region
		}
		return nil
	}

}

class KeyboardButton: UIButton {
	let keyText: String
	let isToggleable: Bool
	var isOn = false

	required init(keyText: String, isToggleable: Bool) {
		self.keyText = keyText
		self.isToggleable = isToggleable
		super.init(frame: .zero)
		addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
		addTarget(self, action: #selector(handleTouchUp), for: [.touchUpInside, .touchDragExit, .touchCancel])

	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	// Add a press-down animation for feedback
	@objc private func handleTouchDown() {
		self.alpha = 0.5
	}

	// Restore to normal state when touch ends
	@objc private func handleTouchUp() {
		UIView.animate(withDuration: 0.2) {
			self.alpha = 1.0
		}
	}
}

// MARK: - Virtual Keyboard
extension ParsecViewController: UIKeyInput, UITextInputTraits {
	var hasText: Bool {
		return true
	}

	var keyboardType: UIKeyboardType {
		get {
			return .asciiCapable
		}
		set {

		}
	}

	// passthrough keyboard: send raw input, dont let iOS autocorrect / smart-substitute / inject text
	var autocorrectionType: UITextAutocorrectionType {
		get { .no }
		set { }
	}
	var spellCheckingType: UITextSpellCheckingType {
		get { .no }
		set { }
	}
	var smartQuotesType: UITextSmartQuotesType {
		get { .no }
		set { }
	}
	var smartDashesType: UITextSmartDashesType {
		get { .no }
		set { }
	}
	var smartInsertDeleteType: UITextSmartInsertDeleteType {
		get { .no }
		set { }
	}
	var autocapitalizationType: UITextAutocapitalizationType {
		get { .none }
		set { }
	}

	override var canBecomeFirstResponder: Bool {
		return workspaceFocused && isStreamVisible
	}

	@discardableResult
	override func resignFirstResponder() -> Bool {
		let resigned = super.resignFirstResponder()
		if resigned {
			clearToolbarModifiers(sendToHost: ParsecBackgroundManager.shared.hasActiveConnection)
		}
		return resigned
	}

	func insertText(_ text: String) {
		guard streamIsActive, !keysPaused else { return }
		// Ignore text synthesized from an already-forwarded physical key. Software
		// keyboard input still works when the hardware keyboard is idle.
		if hardwareKeyboard != nil && ProcessInfo.processInfo.systemUptime - lastHardwareKeyTime < 0.15 { return }
		CParsec.sendVirtualKeyboardInput(text: text)
	}

	func deleteBackward() {
		guard streamIsActive, !keysPaused else { return }
		if hardwareKeyboard != nil && ProcessInfo.processInfo.systemUptime - lastHardwareKeyTime < 0.15 { return }
		CParsec.sendVirtualKeyboardInput(text: "BACKSPACE")
	}

    // copied from moonlight https://github.com/moonlight-stream/moonlight-ios/blob/022352c1667788d8626b659d984a290aa5c25e17/Limelight/Input/StreamView.m#L393
	override var inputAccessoryView: UIView? {

		if let keyboardAccessoriesView {
			return keyboardAccessoriesView
		}
        // Refactored to UIView with autoresizing mask for better landscape support
        // Using frame-based layout for the container to avoid constraint conflicts with keyboard
		let containerView = AccessoryContainerView(frame: CGRect(x: 0, y: 0, width: self.view.bounds.width, height: 94))
        containerView.autoresizingMask = [.flexibleWidth]
        containerView.backgroundColor = .clear

		// Use a simple UIView instead of UIToolbar to avoid constraint conflicts
		let toolbarBackground = UIView(frame: CGRect(x: 0, y: 50, width: containerView.bounds.width, height: 44))
		toolbarBackground.autoresizingMask = [.flexibleWidth, .flexibleTopMargin]
		toolbarBackground.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.9)

		let scrollView = UIScrollView(frame: CGRect(x: 8, y: 0, width: toolbarBackground.bounds.width - 80, height: 44))
		scrollView.autoresizingMask = [.flexibleWidth]
		scrollView.showsHorizontalScrollIndicator = false

		let buttonStackView = UIStackView()
		buttonStackView.axis = .horizontal
		buttonStackView.distribution = .equalSpacing
		buttonStackView.alignment = .center
		buttonStackView.spacing = 8
		buttonStackView.translatesAutoresizingMaskIntoConstraints = false

		let shiftBarButton = createKeyboardButton(displayText: "⇧", keyText: "SHIFT", isToggleable: true)
		let windowsBarButton = createKeyboardButton(displayText: "⌘", keyText: "LGUI", isToggleable: true)
		let tabBarButton = createKeyboardButton(displayText: "⇥", keyText: "TAB", isToggleable: false)
		let escapeBarButton = createKeyboardButton(displayText: "esc", keyText: "UIKeyInputEscape", isToggleable: false)
		let controlBarButton = createKeyboardButton(displayText: "⌃", keyText: "CONTROL", isToggleable: true)
		let altBarButton = createKeyboardButton(displayText: "⌥", keyText: "LALT", isToggleable: true)
		let deleteBarButton = createKeyboardButton(displayText: "Del", keyText: "DELETE", isToggleable: false)
		let f1Button = createKeyboardButton(displayText: "F1", keyText: "F1", isToggleable: false)
		let f2Button = createKeyboardButton(displayText: "F2", keyText: "F2", isToggleable: false)
		let f3Button = createKeyboardButton(displayText: "F3", keyText: "F3", isToggleable: false)
		let f4Button = createKeyboardButton(displayText: "F4", keyText: "F4", isToggleable: false)
		let f5Button = createKeyboardButton(displayText: "F5", keyText: "F5", isToggleable: false)
		let f6Button = createKeyboardButton(displayText: "F6", keyText: "F6", isToggleable: false)
		let f7Button = createKeyboardButton(displayText: "F7", keyText: "F7", isToggleable: false)
		let f8Button = createKeyboardButton(displayText: "F8", keyText: "F8", isToggleable: false)
		let f9Button = createKeyboardButton(displayText: "F9", keyText: "F9", isToggleable: false)
		let f10Button = createKeyboardButton(displayText: "F10", keyText: "F10", isToggleable: false)
		let f11Button = createKeyboardButton(displayText: "F11", keyText: "F11", isToggleable: false)
		let f12Button = createKeyboardButton(displayText: "F12", keyText: "F12", isToggleable: false)
		let upButton = createKeyboardButton(displayText: "↑", keyText: "UP", isToggleable: false)
		let downButton = createKeyboardButton(displayText: "↓", keyText: "DOWN", isToggleable: false)
		let leftButton = createKeyboardButton(displayText: "←", keyText: "LEFT", isToggleable: false)
		let rightButton = createKeyboardButton(displayText: "→", keyText: "RIGHT", isToggleable: false)

		let buttons = [tabBarButton, shiftBarButton, controlBarButton, altBarButton, windowsBarButton, escapeBarButton, f1Button, f2Button, f3Button, f4Button, f5Button, f6Button, f7Button, f8Button, f9Button, f10Button, f11Button, f12Button, deleteBarButton, upButton, downButton, leftButton, rightButton]

		for button in buttons {
			buttonStackView.addArrangedSubview(button)
		}

		scrollView.addSubview(buttonStackView)

		// Set constraints for the stack view inside the scroll view
		NSLayoutConstraint.activate([
			buttonStackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
			buttonStackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
			buttonStackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
			buttonStackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
			buttonStackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
		])

		// Done button with frame-based layout
		let doneButton = UIButton(type: .system)
		doneButton.frame = CGRect(x: toolbarBackground.bounds.width - 70, y: 0, width: 60, height: 44)
		doneButton.autoresizingMask = [.flexibleLeftMargin]
		doneButton.setTitle("Done", for: .normal)
		doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)

		let handle = UIImageView(image: UIImage(systemName: "arrow.up.and.down"))
		handle.frame = CGRect(x: 4, y: 0, width: 40, height: 44)
		handle.contentMode = .center
		handle.tintColor = .label
		handle.isUserInteractionEnabled = true
		handle.isHidden = true
		handle.isAccessibilityElement = true
		handle.accessibilityLabel = "Move screen up or down"
		handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePanHandle(_:))))
		let handleDoubleTap = UITapGestureRecognizer(target: self, action: #selector(handlePanHandleDoubleTap(_:)))
		handleDoubleTap.numberOfTapsRequired = 2
		handle.addGestureRecognizer(handleDoubleTap)
		panHandle = handle
		keyScrollView = scrollView
		keyBarDone = doneButton
		containerView.onLayout = { [weak self] in self?.layoutKeyBar() }

		toolbarBackground.addSubview(scrollView)
		toolbarBackground.addSubview(handle)
		toolbarBackground.addSubview(doneButton)

		containerView.addSubview(toolbarBackground)

		keyboardAccessoriesView = containerView
		return containerView
	}

	func createKeyboardButton(displayText: String, keyText: String, isToggleable: Bool) -> UIButton {
		let button = KeyboardButton(keyText: keyText, isToggleable: isToggleable)

		// Set the image and button properties
		button.setTitle(displayText, for: .normal)
		button.titleLabel?.font = .systemFont(ofSize: 10)
		button.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
		button.titleLabel?.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
		if let label = button.titleLabel {
			label.textAlignment = .center
		}
		button.backgroundColor = .black
		button.layer.cornerRadius = 3.0

		button.titleLabel?.contentMode = .scaleAspectFit

		// Set target and action for button
		button.addTarget(self, action: #selector(toolbarButtonClicked(_:)), for: .touchUpInside)

		return button
	}

	@objc private func inputWasReleased() {
		flushAllTouches()
		clearToolbarModifiers(sendToHost: false)
	}

	private func clearToolbarModifiers(sendToHost: Bool) {
		guard let bar = keyboardAccessoriesView else { return }
		for button in toolbarButtons(in: bar) where button.isOn {
			button.isOn = false
			button.backgroundColor = .black
			if sendToHost {
				CParsec.sendVirtualKeyboardInput(text: button.keyText, isOn: false)
			}
		}
	}

	private func toolbarButtons(in view: UIView) -> [KeyboardButton] {
		let own = (view as? KeyboardButton).map { [$0] } ?? []
		return own + view.subviews.flatMap { toolbarButtons(in: $0) }
	}

	@objc func toolbarButtonClicked(_ sender: KeyboardButton) {
		guard streamIsActive, !keysPaused else { return }
		let isToggleable = sender.isToggleable
		var isOn = sender.isOn

		if isToggleable {
			isOn.toggle()
			if isOn {
				sender.backgroundColor = .lightGray
			} else {
				sender.backgroundColor = .black
			}
		}

		sender.isOn = isOn
		let keyText = sender.keyText

		if isToggleable {
			if isOn {
				CParsec.sendVirtualKeyboardInput(text: keyText, isOn: true)
			} else {
				CParsec.sendVirtualKeyboardInput(text: keyText, isOn: false)
			}
		} else {
			CParsec.sendVirtualKeyboardInput(text: keyText)
		}

	}

	@objc func doneTapped() {
		setKeyboardVisible(false)
	}

	// CRITICAL: This is the robust way to show the keyboard.
    // 1. Dispatch async to ensure view is attached to window.
    // 2. call reloadInputViews() to ensure updated accessory view (especially for rotation).
    // 3. call becomeFirstResponder().
    // 4. Do NOT simplify this to a synchronous call, or it will fail in some race conditions.
	func setKeyboardVisible(_ visible: Bool) {
		guard workspaceFocused else { return }
		postureKeyboardPolicy.userRequestedVisibility(visible)
		requestKeyboardPresentation(visible)
	}

	private func requestKeyboardPresentation(_ visible: Bool) {
		keyboardRequestGeneration += 1
		let generation = keyboardRequestGeneration
		keyboardVisible = visible
		updateTrackpadControls()
		onKeyboardVisibilityChanged?(visible)
		if visible {
			DispatchQueue.main.async { [weak self] in
				guard let self = self, self.keyboardRequestGeneration == generation,
					self.streamIsActive, self.keyboardVisible else { return }
				self.reloadInputViews()
				if !self.becomeFirstResponder() { self.clearKeyboardPresentation() }
			}
		} else {
			resignFirstResponder()
			clearKeyboardPresentation()
		}
	}

}

protocol ParsecTouchInputDelegate: AnyObject {
	// Called on every touch change with the authoritative set of currently-active touches.
	func parsecTouchesUpdated(_ activeTouches: Set<UITouch>, moved: Bool)
	func parsecTouchesCancelled()
}

// A transparent overlay that owns every raw touch and forwards it to the controller. Sitting on
// top of (not inside) the scroll view, it gives deterministic, unfiltered touch delivery with no
// UIScrollView gesture races - the controller decides 1-finger cursor vs 2-finger pinch / scroll.
class TouchOverlayView: UIView {
	weak var inputDelegate: ParsecTouchInputDelegate?

	// Forward the live touch set (excluding ended/cancelled) on every event. External mouse /
	// trackpad input arrives as indirect-pointer touches but is handled entirely by GCMouse, so it's
	// dropped here — otherwise it warps the direct-mode cursor and fights touchpad-mode drags.
	private func forward(_ event: UIEvent?, moved: Bool) {
		let active = (event?.allTouches ?? []).filter { touch in
			guard touch.phase != .ended && touch.phase != .cancelled else { return false }
			if #available(iOS 13.4, *), touch.type == .indirectPointer { return false }
			return true
		}
		inputDelegate?.parsecTouchesUpdated(active, moved: moved)
	}
	override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { forward(event, moved: false) }
	override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { forward(event, moved: true) }
	override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { forward(event, moved: false) }
	override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { inputDelegate?.parsecTouchesCancelled() }
}

final class AccessoryContainerView: UIView {
	var onLayout: (() -> Void)?

	override func layoutSubviews() {
		super.layoutSubviews()
		onLayout?()
	}

	override func safeAreaInsetsDidChange() {
		super.safeAreaInsetsDidChange()
		setNeedsLayout()
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		subviews.contains { $0.frame.contains(point) }
	}
}

// Querying in updateConstraints lets UIKit invalidate this view when reserved
// regions change, including camera changes that preserve the window's bounds.
private final class StreamLayoutView: UIView {
	var foldFrames: [CGRect] = []
	var occlusionFrames: [CGRect] = []
	var onRegionsChanged: (() -> Void)?

	override class var requiresConstraintBasedLayout: Bool { true }

	override var bounds: CGRect {
		didSet {
			if oldValue != bounds { setNeedsUpdateConstraints() }
		}
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		setNeedsUpdateConstraints()
	}

	override func updateConstraints() {
		#if compiler(>=6.4)
		if #available(iOS 27.1, *) {
			let folds = reservedRegions(kind: .division).map { $0.frame }
			let occlusions = reservedRegions(kind: .occlusion).map { $0.frame }
			if folds != foldFrames || occlusions != occlusionFrames {
				foldFrames = folds
				occlusionFrames = occlusions
				onRegionsChanged?()
			}
		}
		#endif
		super.updateConstraints()
	}
}
