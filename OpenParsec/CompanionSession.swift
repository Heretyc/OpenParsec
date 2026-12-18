import Foundation
import Combine
import UIKit
import MetalKit
import ParsecSDK

enum CompanionConnectionPhase: Equatable {
	case idle
	case connecting
	case connected
	case failed(Int32)
}

struct CompanionCursor {
	var position = CGPoint.zero
	var image: CGImage?
	var hotspot = CGPoint.zero
	var hidden = true
	var relative = false
}

private final class CompanionSDKStorage {
	let lock = NSLock()
	var handle: OpaquePointer?

	deinit {
		if let handle = handle {
			ParsecClientDisconnect(handle)
			ParsecDestroy(handle)
		}
	}
}

// SDK calls are serialized per connection. No account or desktop state is copied
// to the primary session's model, clipboard, audio engine or input observers.
final class CompanionSession: ObservableObject {
	let hostID: String
	@Published private(set) var phase: CompanionConnectionPhase = .idle
	@Published private(set) var cursor = CompanionCursor()
	@Published private(set) var hostSize = CGSize(width: 1920, height: 1080)
	@Published private(set) var blocked = false

	private let storage = CompanionSDKStorage()
	private var lock: NSLock { storage.lock }
	private let events = DispatchQueue(label: "OpenParsec companion events", qos: .userInteractive)
	private var timer: DispatchSourceTimer?
	private var handle: OpaquePointer? {
		get { storage.handle }
		set { storage.handle = newValue }
	}
	private weak var renderer: ParsecMetalRenderer?
	private var generation = 0
	private var viewport = CGSize(width: 640, height: 480)
	private var displayScale: CGFloat = 1
	private var pointer = CompanionCursor()
	private var lastMoveSent: CFTimeInterval = 0
	private var lastDimensionsAt: CFTimeInterval = 0
	private var paused = false
	private var hadConnection = false
	private var lastStatus: ParsecStatus = PARSEC_NOT_RUNNING
	private var hostConfig: ParsecUserDataVideoConfig?
	private var resizeWork: DispatchWorkItem?
	private var heldKeys = Set<UInt32>()
	private var heldButtons = Set<UInt32>()
	private var resizeRevision = 0
	private let wantsH265: Bool
	private let preferredBitrate: Int
	private let preferredFPS: Int

	init(hostID: String) {
		self.hostID = hostID
		wantsH265 = SettingsHandler.decoder == .h265
		preferredBitrate = SettingsHandler.bitrate
		preferredFPS = SettingsHandler.preferredFramesPerSecond
	}

	deinit { stop() }

	func makeRenderer(device: MTLDevice, updateImage: @escaping () -> Void = {}) -> ParsecMetalRenderer? {
		let storage = self.storage
		let source = ParsecMetalSource(pollFrame: { [storage] timeout, callback, opaque in
			storage.lock.lock()
			defer { storage.lock.unlock() }
			guard let sdk = storage.handle else { return PARSEC_NOT_RUNNING }
			return ParsecClientPollFrame(sdk, 0, callback, timeout, opaque)
		}, setDimensions: { [weak self] width, height, scale in
			self?.resize(points: CGSize(width: width, height: height), scale: scale)
		}, receivedFrame: { _, _ in }, publishStats: { _, _ in },
			collectStats: { false }, reportError: { _ in })
		let renderer = ParsecMetalRenderer(device, updateImage, source: source)
		self.renderer = renderer
		return renderer
	}

	func start() {
		lock.lock()
		if let handle = handle {
			let status = ParsecClientGetStatus(handle, nil)
			if status == PARSEC_OK || status == PARSEC_CONNECTING { lock.unlock(); return }
			ParsecClientDisconnect(handle)
			ParsecDestroy(handle)
			self.handle = nil
		}
		generation += 1
		let current = generation
		hostConfig = nil
		hadConnection = false
		paused = false
		lastStatus = PARSEC_CONNECTING
		var reserved = Array("{\"ssHost\":\"kessel-ws.parsec.app\"}".utf8)
		reserved.append(0)
		var newHandle: OpaquePointer?
		let initialized = reserved.withUnsafeBytes {
			ParsecInit(ParsecSDKBridge.PARSEC_VER, nil, $0.baseAddress, &newHandle)
		}
		handle = newHandle
		guard initialized == PARSEC_OK, let sdk = handle else {
			lock.unlock()
			publish(current) { $0.phase = .failed(Int32(initialized.rawValue)) }
			return
		}
		var config = clientConfig()
		let result = ParsecClientConnect(sdk, &config, NetworkHandler.clinfo?.session_id, hostID)
		setDimensions(sdk)
		lock.unlock()
		if result != PARSEC_OK && result != PARSEC_CONNECTING {
			publish(current) { $0.phase = .failed(Int32(result.rawValue)) }
			return
		}
		publish(current) { $0.phase = .connecting }
		startEvents()
	}

	func stop() {
		// Stop frame polling before destroying the instance the callback uses.
		renderer?.setRunning(false, layer: nil, fps: 60)
		timer?.cancel()
		timer = nil
		resizeWork?.cancel()
		resizeWork = nil
		lock.lock()
		generation += 1
		let current = generation
		resizeRevision += 1
		if let handle = handle {
			releaseInput(handle)
			ParsecClientDisconnect(handle)
			ParsecDestroy(handle)
		}
		handle = nil
		pointer = CompanionCursor()
		hostConfig = nil
		hadConnection = false
		lock.unlock()
		publish(current) { $0.phase = .idle; $0.cursor = CompanionCursor(); $0.blocked = false }
	}

	func setPaused(_ paused: Bool) {
		withHandle(()) { sdk in
			self.paused = paused
			if paused { releaseInput(sdk) }
			// The second desktop stays silent so the selected desktop owns audio.
			ParsecClientPause(sdk, paused, true)
		}
	}

	func resize(points: CGSize, scale: CGFloat) {
		guard points.width.isFinite, points.height.isFinite, scale.isFinite,
			points.width >= 1, points.height >= 1, scale > 0,
			points.width * scale <= 32768, points.height * scale <= 32768 else { return }
		lock.lock()
		guard viewport != points || displayScale != scale else { lock.unlock(); return }
		viewport = points
		displayScale = scale
		pointer.position.x = min(max(pointer.position.x, 0), points.width)
		pointer.position.y = min(max(pointer.position.y, 0), points.height)
		lastDimensionsAt = CACurrentMediaTime()
		if let handle = handle { setDimensions(handle) }
		resizeRevision += 1
		let revision = resizeRevision
		let current = generation
		lock.unlock()
		resizeWork?.cancel()
		let work = DispatchWorkItem { [weak self] in
			guard let self = self else { return }
			self.lock.lock()
			defer { self.lock.unlock() }
			guard self.generation == current, self.resizeRevision == revision,
				let handle = self.handle, !self.paused else { return }
			self.updateHostConfig(handle)
		}
		resizeWork = work
		events.asyncAfter(deadline: .now() + 0.25, execute: work)
	}

	func move(to point: CGPoint) {
		guard point.x.isFinite, point.y.isFinite else { return }
		withHandle(()) { sdk in
			let position = CGPoint(x: min(max(point.x, 0), viewport.width), y: min(max(point.y, 0), viewport.height))
			let delta = CGPoint(x: position.x - pointer.position.x, y: position.y - pointer.position.y)
			pointer.position = position
			sendMotion(sdk, point: pointer.relative ? delta : position, relative: pointer.relative)
		}
	}

	func move(by delta: CGPoint) {
		guard delta.x.isFinite, delta.y.isFinite else { return }
		withHandle(()) { sdk in
			pointer.position = CGPoint(x: min(max(pointer.position.x + delta.x, 0), viewport.width),
				y: min(max(pointer.position.y + delta.y, 0), viewport.height))
			sendMotion(sdk, point: pointer.relative ? delta : pointer.position, relative: pointer.relative)
		}
	}

	func click(button: UInt32, pressed: Bool) {
		withHandle(()) { sdk in
			if pressed { heldButtons.insert(button) } else { heldButtons.remove(button) }
			var message = ParsecMessage()
			message.type = MESSAGE_MOUSE_BUTTON
			message.mouseButton.button = ParsecMouseButton(rawValue: button)
			message.mouseButton.pressed = pressed
			ParsecClientSendMessage(sdk, &message)
		}
	}

	func scroll(x: Int32, y: Int32) {
		withHandle(()) { sdk in
			var message = ParsecMessage()
			message.type = MESSAGE_MOUSE_WHEEL
			message.mouseWheel.x = x
			message.mouseWheel.y = y
			ParsecClientSendMessage(sdk, &message)
		}
	}

	func key(code: UInt32, pressed: Bool) {
		withHandle(()) { sdk in
			if pressed { heldKeys.insert(code) } else { heldKeys.remove(code) }
			sendKey(sdk, code: code, pressed: pressed)
		}
	}

	func text(_ text: String) {
		// This path mirrors the app's HID translation without clipboard injection.
		for character in text {
			let text = String(character)
			let code: ParsecKeycode?
			let shift: Bool
			if character.isNewline { code = ParsecKeycode(40); shift = false }
			else if character.isWhitespace { code = ParsecKeycode(44); shift = false }
			else if character.isLetter || character.isNumber {
				code = KeyCodeTranslators.parsecKeyCodeTranslator(text.uppercased())
				shift = character.isUppercase
			} else {
				let mapped = KeyCodeTranslators.getParsecKeycode(for: text)
				code = mapped.0 >= 0 ? ParsecKeycode(UInt32(mapped.0)) : nil
				shift = mapped.1
			}
			guard let key = code else { continue }
			withHandle(()) { sdk in
				let shiftAlreadyHeld = heldKeys.contains(225) || heldKeys.contains(229)
				if shift && !shiftAlreadyHeld { sendKey(sdk, code: 225, pressed: true) }
				sendKey(sdk, code: key.rawValue, pressed: true)
				sendKey(sdk, code: key.rawValue, pressed: false)
				if shift && !shiftAlreadyHeld { sendKey(sdk, code: 225, pressed: false) }
			}
		}
	}

	func releaseInput() { withHandle(()) { releaseInput($0) } }

	private func withHandle<T>(_ fallback: T, _ action: (OpaquePointer) -> T) -> T {
		lock.lock()
		defer { lock.unlock() }
		guard let handle = handle else { return fallback }
		return action(handle)
	}

	private func clientConfig() -> ParsecClientConfig {
		var config = ParsecClientConfig()
		config.video.0.decoderIndex = 1
		config.video.0.decoderH265 = wantsH265
		config.video.1.decoderIndex = 1
		config.video.1.decoderH265 = wantsH265
		config.protocol = 1
		config.pngCursor = false
		return config
	}

	private func setDimensions(_ sdk: OpaquePointer) {
		ParsecClientSetDimensions(sdk, 0, UInt32(viewport.width), UInt32(viewport.height), Float(displayScale))
	}

	private func sendMotion(_ sdk: OpaquePointer, point: CGPoint, relative: Bool) {
		var message = ParsecMessage()
		message.type = MESSAGE_MOUSE_MOTION
		message.mouseMotion.x = Int32(clamping: Int(point.x.rounded()))
		message.mouseMotion.y = Int32(clamping: Int(point.y.rounded()))
		message.mouseMotion.relative = relative
		ParsecClientSendMessage(sdk, &message)
		lastMoveSent = CACurrentMediaTime()
		let cursor = pointer
		publish(generation) { $0.cursor = cursor }
	}

	private func sendKey(_ sdk: OpaquePointer, code: UInt32, pressed: Bool) {
		var message = ParsecMessage()
		message.type = MESSAGE_KEYBOARD
		message.keyboard.code = ParsecKeycode(code)
		message.keyboard.pressed = pressed
		ParsecClientSendMessage(sdk, &message)
	}

	private func releaseInput(_ sdk: OpaquePointer) {
		var message = ParsecMessage()
		message.type = MESSAGE_RELEASE
		ParsecClientSendMessage(sdk, &message)
		heldKeys.removeAll()
		heldButtons.removeAll()
	}

	private func startEvents() {
		timer?.cancel()
		let timer = DispatchSource.makeTimerSource(queue: events)
		timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(4))
		timer.setEventHandler { [weak self] in self?.pollEvents() }
		self.timer = timer
		timer.resume()
	}

	private func pollEvents() {
		withHandle(()) { sdk in
			var status = ParsecClientStatus()
			let result = ParsecClientGetStatus(sdk, &status)
			let current = generation
			if result != lastStatus {
				lastStatus = result
				publish(current) { session in
					session.phase = result == PARSEC_OK ? .connected : result == PARSEC_CONNECTING ? .connecting : .failed(Int32(result.rawValue))
				}
			}
			if status.decoder.0.width > 0 && status.decoder.0.height > 0 {
				let size = CGSize(width: Int(status.decoder.0.width), height: Int(status.decoder.0.height))
				publish(current) { if $0.hostSize != size { $0.hostSize = size } }
			}
			if result == PARSEC_OK && !hadConnection {
				hadConnection = true
				releaseInput(sdk)
				setDimensions(sdk)
				ParsecClientPause(sdk, paused, true)
				sendUserData(sdk, type: .getVideoConfig, data: Data())
			}
			for _ in 0..<32 {
				var event = ParsecClientEvent()
				guard ParsecClientPollEvents(sdk, 0, &event) else { break }
				if event.type == CLIENT_EVENT_CURSOR { receiveCursor(event.cursor, sdk: sdk) }
				else if event.type == CLIENT_EVENT_USER_DATA { receiveUserData(event.userData, sdk: sdk) }
				else if event.type == CLIENT_EVENT_BLOCKED { publish(current) { $0.blocked = true } }
				else if event.type == CLIENT_EVENT_UNBLOCKED { publish(current) { $0.blocked = false } }
			}
		}
	}

	private func receiveCursor(_ event: ParsecClientCursorEvent, sdk: OpaquePointer) {
		pointer.hidden = event.cursor.hidden
		pointer.relative = event.cursor.relative
		if !pointer.relative && CACurrentMediaTime() - lastMoveSent > 0.3 && CACurrentMediaTime() - lastDimensionsAt > 0.3 {
			pointer.position = CGPoint(x: min(CGFloat(event.cursor.positionX), viewport.width), y: min(CGFloat(event.cursor.positionY), viewport.height))
		}
		if event.cursor.imageUpdate, let bytes = ParsecGetBuffer(sdk, event.key) {
			defer { ParsecFree(bytes) }
			let width = Int(event.cursor.width), height = Int(event.cursor.height), count = Int(event.cursor.size)
			if width > 0, height > 0, width <= 1024, height <= 1024, count >= width * height * 4,
				let provider = CGDataProvider(data: NSData(bytes: bytes, length: width * height * 4)) {
				pointer.image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
					bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
					bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
					decode: nil, shouldInterpolate: true, intent: .defaultIntent)
				pointer.hotspot = CGPoint(x: Int(event.cursor.hotX), y: Int(event.cursor.hotY))
			}
		}
		let cursor = pointer
		publish(generation) { $0.cursor = cursor }
	}

	private func receiveUserData(_ event: ParsecClientUserDataEvent, sdk: OpaquePointer) {
		guard let bytes = ParsecGetBuffer(sdk, event.key) else { return }
		defer { ParsecFree(bytes) }
		guard event.id == ParsecUserDataType.setVideoConfig.rawValue else { return }
		let maximumLength = 64 * 1024
		let count = strnlen(bytes.assumingMemoryBound(to: CChar.self), maximumLength)
		guard count < maximumLength, let config = try? JSONDecoder().decode(ParsecUserDataVideoConfig.self, from: Data(bytes: bytes, count: count)), !config.video.isEmpty else { return }
		let first = hostConfig == nil
		hostConfig = config
		if first { updateHostConfig(sdk) }
	}

	private func updateHostConfig(_ sdk: OpaquePointer) {
		guard var config = hostConfig, !config.video.isEmpty else { return }
		config.video[0].resolutionX = Int((viewport.width * displayScale).rounded())
		config.video[0].resolutionY = Int((viewport.height * displayScale).rounded())
		if preferredBitrate > 0 { config.video[0].encoderMaxBitrate = preferredBitrate }
		config.video[0].encoderFPS = preferredFPS > 0 ? preferredFPS : 60
		guard let data = try? JSONEncoder().encode(config) else { return }
		sendUserData(sdk, type: .setVideoConfig, data: data)
	}

	private func sendUserData(_ sdk: OpaquePointer, type: ParsecUserDataType, data: Data) {
		var bytes = data
		bytes.append(0)
		bytes.withUnsafeBytes { buffer in
			ParsecClientSendUserData(sdk, type.rawValue, buffer.baseAddress?.assumingMemoryBound(to: CChar.self))
		}
	}

	private func publish(_ expected: Int, _ update: @escaping (CompanionSession) -> Void) {
		DispatchQueue.main.async { [weak self] in
			guard let self = self else { return }
			self.lock.lock()
			let valid = self.generation == expected
			self.lock.unlock()
			if valid { update(self) }
		}
	}
}
