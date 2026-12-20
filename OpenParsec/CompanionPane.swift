import SwiftUI
import UIKit
import MetalKit
import ParsecSDK

struct CompanionPane: View {
	let host: IdentifiableHostInfo
	let focused: Bool
	let onFocus: () -> Void
	let onClose: () -> Void
	@StateObject private var session: CompanionSession
	@State private var keyboardShown = false
	@State private var fullscreen: Bool
	@State private var retry = 0

	init(host: IdentifiableHostInfo, focused: Bool, onFocus: @escaping () -> Void, onClose: @escaping () -> Void) {
		self.host = host
		self.focused = focused
		self.onFocus = onFocus
		self.onClose = onClose
		_session = StateObject(wrappedValue: CompanionSession(hostID: host.id))
		_fullscreen = State(initialValue: AdaptiveDisplay.fullscreen(host.id))
	}

	var body: some View {
		VStack(spacing: 0) {
			HStack(spacing: 10) {
				Button(action: onFocus) {
					HStack(spacing: 7) {
						Image(systemName: "desktopcomputer")
						Text(host.hostname).fontWeight(.semibold).lineLimit(1)
					}
					.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
				}
				.accessibilityLabel("Focus " + host.hostname)
				if session.adaptive {
					Button {
						fullscreen.toggle()
						AdaptiveDisplay.setFullscreen(fullscreen, host.id)
					} label: {
						HStack(spacing: 5) {
							Image(systemName: fullscreen ? "checkmark.square.fill" : "square")
							Text("Fullscreen").font(.caption)
						}
						.frame(minHeight: 44)
					}
					.accessibilityLabel("Fullscreen")
					.accessibilityValue(fullscreen ? "On" : "Off")
				}
				Button {
					onFocus()
					keyboardShown.toggle()
				} label: {
					Image(systemName: keyboardShown ? "keyboard.chevron.compact.down" : "keyboard")
						.frame(width: 44, height: 44)
				}
				.accessibilityLabel(keyboardShown ? "Hide keyboard" : "Show keyboard")
				Button(action: onClose) {
					Image(systemName: "xmark").frame(width: 44, height: 44)
				}
				.accessibilityLabel("Close " + host.hostname)
			}
			.padding(.horizontal, 10)
			.foregroundColor(.white)
			.background(focused ? Color.accentColor.opacity(0.6) : Color(white: 0.15))

			ZStack {
				CompanionSurface(session: session, focused: focused,
					fullscreen: fullscreen,
					keyboardShown: keyboardShown, connected: session.phase == .connected,
					retry: retry, onFocus: onFocus)
				ResolutionMismatchStats(status: session.resolutionStatus)
					.frame(maxHeight: .infinity, alignment: .top)
				if let message = connectionMessage {
					VStack(spacing: 12) {
						if case .connecting = session.phase { ProgressView().tint(.white) }
						Text(message).multilineTextAlignment(.center)
						if case .failed = session.phase {
							Button("Try Again") { retry += 1 }
								.buttonStyle(.borderedProminent)
								.frame(minHeight: 44)
						}
					}
					.foregroundColor(.white)
					.padding(20)
					.background(Color.black.opacity(0.8))
					.cornerRadius(12)
					.padding()
				}
				if session.blocked {
					Text("The host is using this desktop")
						.font(.callout)
						.foregroundColor(.white)
						.padding(12)
						.background(Color.black.opacity(0.8))
						.cornerRadius(10)
						.padding()
						.frame(maxHeight: .infinity, alignment: .top)
						.allowsHitTesting(false)
				}
			}
			.background(Color.black)
			.clipped()
		}
		.ignoresSafeArea(.keyboard, edges: session.adaptive ? .bottom : [])
		.overlay(ResolutionStatusToolbar(status: session.resolutionStatus, visible: true))
		.overlay(Rectangle().stroke(focused ? Color.accentColor : Color.white.opacity(0.2), lineWidth: focused ? 2 : 1).allowsHitTesting(false))
		.onChange(of: focused) { value in
			if !value { keyboardShown = false }
		}
		.accessibilityElement(children: .contain)
	}

	private var connectionMessage: String? {
		switch session.phase {
		case .idle: return "Preparing " + host.hostname
		case .connecting: return (session.waitingForApproval ? "Waiting for approval from " : "Connecting to ") + host.hostname
		case .connected: return nil
		case .failed(let code): return ParsecStatus(rawValue: code).readable(connecting: true)
		}
	}
}

private struct CompanionSurface: UIViewControllerRepresentable {
	let session: CompanionSession
	let focused: Bool
	let fullscreen: Bool
	let keyboardShown: Bool
	let connected: Bool
	let retry: Int
	let onFocus: () -> Void

	func makeUIViewController(context: Context) -> CompanionViewController {
		CompanionViewController(session: session)
	}

	func updateUIViewController(_ controller: CompanionViewController, context: Context) {
		controller.apply(focused: focused, fullscreen: fullscreen, keyboardShown: keyboardShown,
			connected: connected, retry: retry, onFocus: onFocus)
	}

	static func dismantleUIViewController(_ controller: CompanionViewController, coordinator: ()) {
		controller.close()
	}
}

private final class CompanionMetalView: MTKView {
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

private final class CompanionViewController: UIViewController {
	private let session: CompanionSession
	private let surface = CompanionMetalView(frame: .zero, device: nil)
	private let desktop = UIView()
	private let cursor = UIImageView()
	private let input = CompanionInputView()
	private var renderer: ParsecMetalRenderer?
	private var visible = false
	private var connected = false
	private var sceneInactive = false
	private var started = false
	private var closed = false
	private var retry = 0
	private var requestedFocus = false
	private var requestedKeyboard = false
	private var lastRunning: Bool?
	private var lastFrameRate = 0
	private var rendering = false
	private var fullscreen = false
	private var relativeZoom: CGFloat = 1
	private var viewportOffset = CGPoint.zero
	private var viewportSize = CGSize.zero
	private var pictureSize = CGSize.zero
	private var lastCursorPosition: CGPoint?
	private var keyboardFrameInScreen: CGRect?

	init(session: CompanionSession) {
		self.session = session
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .black
		view.clipsToBounds = true
		surface.colorPixelFormat = .bgra8Unorm
		surface.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
		surface.autoResizeDrawable = false
		surface.isPaused = true
		if let device = MTLCreateSystemDefaultDevice() {
			renderer = session.makeRenderer(device: device) { [weak self] in
				DispatchQueue.main.async { [weak self] in self?.updateCursor() }
			}
		}
		surface.device = renderer?.device
		surface.delegate = renderer
		surface.onDisplayChange = { [weak self] in
			self?.view.setNeedsLayout()
			self?.updateActivity()
		}
		view.addSubview(desktop)
		desktop.addSubview(surface)
		cursor.isUserInteractionEnabled = false
		desktop.addSubview(cursor)
		input.session = session
		input.remotePoint = { [weak self] point in
			guard let self = self else { return point }
			return self.desktop.convert(point, from: self.input)
		}
		input.onZoom = { [weak self] factor, anchor in self?.zoom(by: factor, anchor: anchor) }
		input.onViewportPan = { [weak self] delta in self?.pan(by: delta) }
		view.addSubview(input)
		for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
			NotificationCenter.default.addObserver(self, selector: #selector(sceneActivity(_:)), name: name, object: nil)
		}
		NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
		NotificationCenter.default.addObserver(self, selector: #selector(keyboardHidden(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
	}

	deinit { NotificationCenter.default.removeObserver(self) }

	@objc private func sceneActivity(_ notification: Notification) {
		guard let scene = notification.object as? UIWindowScene, scene === view.window?.windowScene else { return }
		sceneInactive = notification.name == UIScene.willDeactivateNotification
		updateActivity()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		visible = true
		updateActivity()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		visible = false
		updateActivity()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		input.frame = view.bounds
		desktop.bounds = view.bounds
		surface.frame = desktop.bounds
		let scale = max(1, view.traitCollection.displayScale)
		surface.contentScaleFactor = scale
		session.resize(points: surface.bounds.size, scale: scale,
			innerPixels: AdaptiveDisplay.innerPixels(view.window))
		updateViewport()
		updateCursor()
	}

	func apply(focused: Bool, fullscreen: Bool, keyboardShown: Bool, connected: Bool, retry: Int, onFocus: @escaping () -> Void) {
		loadViewIfNeeded()
		guard !closed else { return }
		self.connected = connected
		requestedFocus = focused
		requestedKeyboard = keyboardShown
		let fill = session.adaptive && fullscreen
		if self.fullscreen != fill {
			self.fullscreen = fill
			relativeZoom = 1
			viewportSize = .zero
		}
		input.viewportGesturesEnabled = session.adaptive
		input.onFocus = onFocus
		if self.retry != retry {
			self.retry = retry
			stopRenderer()
			session.stop()
			renderer?.reset()
			started = false
			lastRunning = nil
		}
		if !focused || !keyboardShown { keyboardFrameInScreen = nil }
		updateViewport()
		updateActivity()
	}

	private func updateActivity() {
		guard isViewLoaded, !closed else { return }
		let running = visible && !sceneInactive && surface.window?.windowScene?.activationState == .foregroundActive
		input.setFocused(requestedFocus && running && connected, keyboardShown: requestedKeyboard)
		if running && !started {
			started = true
			session.start()
		}
		let activityChanged = lastRunning != running
		if activityChanged { session.setPaused(!running) }
		let maximum = surface.window?.screen.maximumFramesPerSecond ?? 60
		let preferred = SettingsHandler.preferredFramesPerSecond
		let fps = preferred == 0 ? maximum : min(max(1, preferred), maximum)
		surface.preferredFramesPerSecond = fps
		let shouldDraw = running && connected
		if shouldDraw != rendering || (shouldDraw && fps != lastFrameRate) {
			if rendering { stopRenderer() }
			renderer?.setRunning(shouldDraw, layer: surface.layer as? CAMetalLayer, fps: fps)
			rendering = shouldDraw
		}
		surface.isPaused = !shouldDraw
		lastRunning = running
		lastFrameRate = fps
	}

	private func stopRenderer() {
		rendering = false
		surface.isPaused = true
		renderer?.setRunning(false, layer: nil, fps: 60)
	}

	func close() {
		guard !closed else { return }
		closed = true
		input.setFocused(false, keyboardShown: false)
		stopRenderer()
		surface.delegate = nil
		session.stop()
	}

	private func updateCursor() {
		let state = session.cursor
		cursor.isHidden = state.hidden || state.image == nil
		let moved = lastCursorPosition != state.position
		lastCursorPosition = state.position
		updateViewport(followCursor: moved && !state.hidden && !state.relative)
		guard let image = state.image else { return }
		cursor.image = UIImage(cgImage: image)
		cursor.frame = CGRect(x: state.position.x - state.hotspot.x,
			y: state.position.y - state.hotspot.y, width: CGFloat(image.width), height: CGFloat(image.height))
	}

	private var visibleViewport: CGRect {
		guard requestedFocus, requestedKeyboard, let frame = keyboardFrameInScreen,
			let screen = view.window?.screen else { return view.bounds }
		let keyboard = view.convert(frame, from: screen.coordinateSpace)
		let overlap = view.bounds.intersection(keyboard)
		guard !overlap.isNull, overlap.width >= view.bounds.width * 0.8,
			overlap.maxY >= view.bounds.maxY - 1 else { return view.bounds }
		return CGRect(x: 0, y: 0, width: view.bounds.width, height: max(1, overlap.minY))
	}

	private var localZoom: CGFloat {
		let base = fullscreen ? StreamViewport.fillScale(host: session.hostSize, viewport: view.bounds.size) : 1
		return base * relativeZoom
	}

	private func updateViewport(followCursor: Bool = false) {
		let size = view.bounds.size
		guard session.adaptive else {
			desktop.transform = .identity
			desktop.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
			return
		}
		let host = session.hostSize
		guard size.width > 0, size.height > 0, host.width > 0, host.height > 0 else { return }
		let visible = visibleViewport
		let zoom = localZoom
		let fit = min(size.width / host.width, size.height / host.height)
		let picture = CGRect(x: (size.width - host.width * fit) / 2,
			y: (size.height - host.height * fit) / 2, width: host.width * fit, height: host.height * fit)
		let geometryChanged = viewportSize != size || pictureSize != host
		if geometryChanged {
			viewportSize = size
			pictureSize = host
			viewportOffset = CGPoint(x: size.width * zoom / 2 - visible.midX,
				y: size.height * zoom / 2 - visible.midY)
		}
		let cursor = session.cursor
		if followCursor || (geometryChanged && !cursor.hidden && !cursor.relative && cursor.image != nil) {
			viewportOffset = CGPoint(x: session.cursor.position.x * zoom - visible.midX,
				y: session.cursor.position.y * zoom - visible.midY)
		}
		func offset(_ value: CGFloat, lower: CGFloat, upper: CGFloat, visibleMin: CGFloat, visibleMax: CGFloat) -> CGFloat {
			let minimum = lower * zoom - visibleMin
			let maximum = upper * zoom - visibleMax
			return minimum <= maximum ? min(max(value, minimum), maximum) : (minimum + maximum) / 2
		}
		viewportOffset.x = offset(viewportOffset.x, lower: picture.minX, upper: picture.maxX,
			visibleMin: visible.minX, visibleMax: visible.maxX)
		viewportOffset.y = offset(viewportOffset.y, lower: picture.minY, upper: picture.maxY,
			visibleMin: visible.minY, visibleMax: visible.maxY)
		desktop.transform = CGAffineTransform(scaleX: zoom, y: zoom)
		desktop.center = CGPoint(x: size.width * zoom / 2 - viewportOffset.x,
			y: size.height * zoom / 2 - viewportOffset.y)
	}

	private func zoom(by factor: CGFloat, anchor: CGPoint) {
		guard session.adaptive, factor.isFinite, factor > 0, view.bounds.width > 0, view.bounds.height > 0 else { return }
		let point = desktop.convert(anchor, from: input)
		relativeZoom = min(max(relativeZoom * factor, 1), 5)
		viewportOffset = CGPoint(x: point.x * localZoom - anchor.x, y: point.y * localZoom - anchor.y)
		updateViewport()
	}

	private func pan(by delta: CGPoint) {
		guard session.adaptive else { return }
		viewportOffset.x -= delta.x
		viewportOffset.y -= delta.y
		updateViewport()
	}

	@objc private func keyboardChanged(_ notification: Notification) {
		guard requestedFocus, requestedKeyboard, input.isFirstResponder,
			(notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool) != false,
			let frame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
		keyboardFrameInScreen = frame
		let cursor = session.cursor
		updateViewport(followCursor: !cursor.hidden && !cursor.relative && cursor.image != nil)
	}

	@objc private func keyboardHidden(_ notification: Notification) {
		keyboardFrameInScreen = nil
		updateViewport()
	}
}

private final class CompanionInputView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
	weak var session: CompanionSession?
	var onFocus: (() -> Void)?
	var remotePoint: ((CGPoint) -> CGPoint)?
	var onZoom: ((CGFloat, CGPoint) -> Void)?
	var onViewportPan: ((CGPoint) -> Void)?
	var viewportGesturesEnabled = false {
		didSet {
			viewportPanButton?.isHidden = !viewportGesturesEnabled
			for gesture in viewportRecognizers { gesture.isEnabled = viewportGesturesEnabled }
			if !viewportGesturesEnabled { pinching = false }
		}
	}
	private var viewportRecognizers: [UIGestureRecognizer] = []
	private var hasDesktopFocus = false
	private var keyboardShown = false
	private var heldKeys = Set<UInt32>()
	private var heldModifiers = Set<UInt32>()
	private var dragging = false
	private var lastScroll = CGPoint.zero
	private var pinching = false
	private var viewportPanButton: UIButton?
	private let hiddenKeyboard = UIView(frame: .zero)
	var hasText: Bool { true }
	var autocorrectionType: UITextAutocorrectionType = .no
	var autocapitalizationType: UITextAutocapitalizationType = .none
	var spellCheckingType: UITextSpellCheckingType = .no
	var keyboardAppearance: UIKeyboardAppearance = .dark
	var keyboardType: UIKeyboardType = .default
	var returnKeyType: UIReturnKeyType = .default
	var enablesReturnKeyAutomatically = false
	override var canBecomeFirstResponder: Bool { hasDesktopFocus }
	override var inputView: UIView? { keyboardShown ? nil : hiddenKeyboard }
	override var inputAccessoryView: UIView? { keyboardShown ? keyToolbar : nil }

	override init(frame: CGRect) {
		super.init(frame: frame)
		isMultipleTouchEnabled = true
		backgroundColor = .clear
		accessibilityLabel = "Remote desktop. Tap to click, drag with one finger, tap with two fingers to right click, or swipe with two fingers to scroll."
		let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
		let rightTap = UITapGestureRecognizer(target: self, action: #selector(rightTap(_:)))
		rightTap.numberOfTouchesRequired = 2
		tap.require(toFail: rightTap)
		let drag = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
		drag.maximumNumberOfTouches = 1
		let hold = UILongPressGestureRecognizer(target: self, action: #selector(hold(_:)))
		hold.minimumPressDuration = 0.35
		let scroll = UIPanGestureRecognizer(target: self, action: #selector(scroll(_:)))
		scroll.minimumNumberOfTouches = 2
		scroll.maximumNumberOfTouches = 2
		let hover = UIHoverGestureRecognizer(target: self, action: #selector(hover(_:)))
		let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
		let viewportPan = UIPanGestureRecognizer(target: self, action: #selector(viewportPan(_:)))
		viewportPan.minimumNumberOfTouches = 3
		viewportPan.maximumNumberOfTouches = 3
		viewportRecognizers = [pinch, viewportPan]
		for gesture in viewportRecognizers { gesture.isEnabled = viewportGesturesEnabled }
		for gesture in [tap, rightTap, drag, hold, scroll, hover, pinch, viewportPan] {
			gesture.delegate = self
			addGestureRecognizer(gesture)
		}
		if #available(iOS 13.4, *) {
			let secondary = UITapGestureRecognizer(target: self, action: #selector(rightTap(_:)))
			secondary.buttonMaskRequired = .secondary
			secondary.delegate = self
			addGestureRecognizer(secondary)
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func setFocused(_ value: Bool, keyboardShown: Bool) {
		let changed = hasDesktopFocus != value
		let keyboardChanged = self.keyboardShown != keyboardShown
		let wasFocused = hasDesktopFocus
		hasDesktopFocus = value
		if !value && wasFocused { suspend() }
		self.keyboardShown = keyboardShown
		if value, window != nil, !isFirstResponder { becomeFirstResponder() }
		if keyboardChanged && isFirstResponder { releaseModifiers(); reloadInputViews() }
		if changed && !value { resignFirstResponder() }
	}

	func suspend() {
		hasDesktopFocus = false
		pinching = false
		for gesture in gestureRecognizers ?? [] {
			let enabled = gesture.isEnabled
			gesture.isEnabled = false
			gesture.isEnabled = enabled
		}
		endDrag()
		releaseModifiers()
		for code in heldKeys { session?.key(code: code, pressed: false) }
		heldKeys.removeAll()
		session?.releaseInput()
		resignFirstResponder()
	}

	func insertText(_ text: String) {
		guard hasDesktopFocus else { return }
		session?.text(text)
	}

	func deleteBackward() {
		guard hasDesktopFocus else { return }
		session?.key(code: 42, pressed: true)
		session?.key(code: 42, pressed: false)
	}

	override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		guard hasDesktopFocus else { super.pressesBegan(presses, with: event); return }
		for press in presses {
			guard let key = press.key else { continue }
			let code = UInt32(key.keyCode.rawValue)
			heldKeys.insert(code)
			session?.key(code: code, pressed: true)
		}
	}

	override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { release(presses) }
	override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { release(presses) }

	private func release(_ presses: Set<UIPress>) {
		for press in presses {
			guard let key = press.key else { continue }
			let code = UInt32(key.keyCode.rawValue)
			if heldKeys.remove(code) != nil { session?.key(code: code, pressed: false) }
		}
	}

	override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
		guard hasDesktopFocus else {
			if !(gestureRecognizer is UIHoverGestureRecognizer) { onFocus?() }
			return false
		}
		return true
	}

	private func point(_ recognizer: UIGestureRecognizer) -> CGPoint {
		let local = recognizer.location(in: self)
		let p = remotePoint?(local) ?? local
		return CGPoint(x: min(max(0, p.x), bounds.width), y: min(max(0, p.y), bounds.height))
	}

	private func click(_ button: UInt32, at point: CGPoint) {
		guard hasDesktopFocus else { return }
		session?.move(to: point)
		session?.click(button: button, pressed: true)
		session?.click(button: button, pressed: false)
	}

	@objc private func tap(_ gesture: UITapGestureRecognizer) { click(1, at: point(gesture)) }
	@objc private func rightTap(_ gesture: UITapGestureRecognizer) { click(3, at: point(gesture)) }

	@objc private func drag(_ gesture: UIPanGestureRecognizer) {
		guard hasDesktopFocus else { endDrag(); return }
		switch gesture.state {
		case .began:
			session?.move(to: point(gesture))
			session?.click(button: 1, pressed: true)
			dragging = true
		case .changed: session?.move(to: point(gesture))
		case .ended, .cancelled, .failed: endDrag()
		default: break
		}
	}

	@objc private func hold(_ gesture: UILongPressGestureRecognizer) {
		guard hasDesktopFocus else { endDrag(); return }
		switch gesture.state {
		case .began:
			session?.move(to: point(gesture))
			session?.click(button: 1, pressed: true)
			dragging = true
		case .changed: session?.move(to: point(gesture))
		case .ended, .cancelled, .failed: endDrag()
		default: break
		}
	}

	private func endDrag() {
		if dragging { session?.click(button: 1, pressed: false) }
		dragging = false
	}

	@objc private func scroll(_ gesture: UIPanGestureRecognizer) {
		guard hasDesktopFocus else { return }
		if gesture.state == .began { endDrag(); lastScroll = .zero }
		let translation = gesture.translation(in: self)
		if pinching { lastScroll = translation; return }
		let dx = (translation.x - lastScroll.x) / 12
		let dy = (translation.y - lastScroll.y) / 12
		let x = Int32(dx.rounded(.towardZero)), y = Int32(dy.rounded(.towardZero))
		if x != 0 || y != 0 {
			session?.scroll(x: x, y: y)
			lastScroll.x += CGFloat(x) * 12
			lastScroll.y += CGFloat(y) * 12
		}
	}

	@objc private func hover(_ gesture: UIHoverGestureRecognizer) {
		if hasDesktopFocus && (gesture.state == .began || gesture.state == .changed) { session?.move(to: point(gesture)) }
	}

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
		gestureRecognizer is UIPinchGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer
	}

	@objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
		guard hasDesktopFocus, viewportGesturesEnabled else { return }
		if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
			pinching = false
			return
		}
		guard pinching || abs(gesture.scale - 1) >= 0.035 else { return }
		pinching = true
		endDrag()
		onZoom?(gesture.scale, gesture.location(in: self))
		gesture.scale = 1
	}

	@objc private func viewportPan(_ gesture: UIPanGestureRecognizer) {
		guard hasDesktopFocus, viewportGesturesEnabled else { return }
		endDrag()
		onViewportPan?(gesture.translation(in: self))
		gesture.setTranslation(.zero, in: self)
	}

	private lazy var keyToolbar: UIView = {
		let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 0, height: 44), inputViewStyle: .keyboard)
		let scroll = UIScrollView()
		scroll.showsHorizontalScrollIndicator = false
		scroll.translatesAutoresizingMaskIntoConstraints = false
		let row = UIStackView()
		row.axis = .horizontal
		row.distribution = .fillEqually
		row.translatesAutoresizingMaskIntoConstraints = false
		let pan = UIButton(type: .system)
		viewportPanButton = pan
		pan.isHidden = !viewportGesturesEnabled
		pan.setImage(UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right"), for: .normal)
		pan.accessibilityLabel = "Move screen"
		if viewportGesturesEnabled { pan.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true }
		pan.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(viewportPan(_:))))
		row.addArrangedSubview(pan)
		for (title, code) in [("Esc", UInt32(41)), ("Tab", 43), ("Ctrl", 224), ("Alt", 226), ("Win", 227), ("Left", 80), ("Down", 81), ("Up", 82), ("Right", 79)] {
			let button = UIButton(type: .system)
			button.setTitle(title, for: .normal)
			button.tag = Int(code)
			button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
			button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
			button.addTarget(self, action: #selector(toolbarKey(_:)), for: .touchUpInside)
			row.addArrangedSubview(button)
		}
		scroll.addSubview(row)
		bar.addSubview(scroll)
		NSLayoutConstraint.activate([
			scroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
			scroll.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
			scroll.topAnchor.constraint(equalTo: bar.topAnchor),
			scroll.heightAnchor.constraint(equalToConstant: 44),
			row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
			row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
			row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
			row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
		])
		return bar
	}()

	@objc private func toolbarKey(_ button: UIButton) {
		guard hasDesktopFocus else { return }
		let code = UInt32(button.tag)
		if [224, 226, 227].contains(code) {
			let pressed = !heldModifiers.contains(code)
			if pressed { heldModifiers.insert(code) } else { heldModifiers.remove(code) }
			button.backgroundColor = pressed ? .systemBlue : .clear
			session?.key(code: code, pressed: pressed)
		} else {
			session?.key(code: code, pressed: true)
			session?.key(code: code, pressed: false)
		}
	}

	private func releaseModifiers() {
		for code in heldModifiers { session?.key(code: code, pressed: false) }
		heldModifiers.removeAll()
		clearModifierButtons(in: keyToolbar)
	}

	private func clearModifierButtons(in view: UIView) {
		if let button = view as? UIButton { button.backgroundColor = .clear }
		for child in view.subviews { clearModifierButtons(in: child) }
	}
}
