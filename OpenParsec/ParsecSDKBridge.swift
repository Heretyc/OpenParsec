import ParsecSDK
import MetalKit
import UIKit
import MetricKit
import os

let sdkLog = OSLog(subsystem: "com.aigch.OpenParsec", category: "sdk")
let appLog = OSLog(subsystem: "com.aigch.OpenParsec", category: "app")

final class DiagnosticReports: NSObject, MXMetricManagerSubscriber {
	static let shared = DiagnosticReports()
	private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics", isDirectory: true)

	var files: [URL] {
		((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
	}

	func didReceive(_ payloads: [MXDiagnosticPayload]) {
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let stamp = DateFormatter()
		stamp.locale = Locale(identifier: "en_US_POSIX")
		stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
		for (i, payload) in payloads.enumerated() {
			try? payload.jsonRepresentation().write(to: folder.appendingPathComponent("OpenParsec report \(stamp.string(from: payload.timeStampEnd)) \(i).json"))
		}
		for old in files.dropFirst(10) {
			try? FileManager.default.removeItem(at: old)
		}
		appNote("[diag] \(payloads.count) crash or hang reports received")
	}
}

final class ConnectionLog: ObservableObject {
	static let shared = ConnectionLog()

	private struct Entry {
		var at: Date
		let text: String
		var count: Int
	}

	@Published private(set) var lines: [String] = []
	private var entries: [Entry] = []
	private let lock = NSLock()
	private var pending: [(at: Date, text: String)] = []
	private var flushScheduled = false
	private let clock: DateFormatter = {
		let f = DateFormatter()
		f.dateFormat = "HH:mm:ss.S"
		return f
	}()

	func add(_ text: String) {
		lock.lock()
		pending.append((Date(), text))
		let schedule = !flushScheduled
		flushScheduled = true
		lock.unlock()
		if schedule {
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.flush() }
		}
	}

	private func flush() {
		lock.lock()
		let fresh = pending
		pending.removeAll()
		flushScheduled = false
		lock.unlock()
		for item in fresh {
			if let last = entries.indices.last, entries[last].text == item.text {
				entries[last].count += 1
				entries[last].at = item.at
			} else {
				entries.append(Entry(at: item.at, text: item.text, count: 1))
			}
		}
		if entries.count > 200 {
			entries.removeFirst(entries.count - 200)
		}
		lines = entries.map { "\(clock.string(from: $0.at)) \($0.text)\($0.count > 1 ? " x\($0.count)" : "")" }
	}

	func export(header: String) -> String {
		let stamp = DateFormatter()
		stamp.locale = Locale(identifier: "en_US_POSIX")
		stamp.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
		let body = entries.map { "[\(stamp.string(from: $0.at))] \($0.text)\($0.count > 1 ? " x\($0.count)" : "")" }
		return ([header, ""] + body).joined(separator: "\n") + "\n"
	}
}

func appNote(_ text: String) {
	os_log("%{public}@", log: appLog, text)
	ConnectionLog.shared.add(text)
}

enum RendererType: Int {
	case opengl
    case metal
}

enum DecoderPref: Int {
    case h264 = 0
    case h265 = 1
}

enum VideoScaling: Int {
	case fit
	case fill
	case stretch
}

enum CursorMode: Int {
    case touchpad = 0
    case direct = 1
}

enum RightClickPosition: Int {
	case firstFinger = 0
	case middle = 1
	case secondFinger = 2
}

enum MenuSwipeEdge: Int {
	case left
	case right
	case off
}

struct KeyBoardKeyEvent {
	var input: UIKey?
	var isPressBegin: Bool
}

class ParsecSDKBridge: ParsecService {
	var hostWidth: Float = 1920

	var hostHeight: Float = 1080

	static let PARSEC_VER: UInt32 = UInt32((PARSEC_VER_MAJOR << 16) | PARSEC_VER_MINOR)

	private var _parsec: OpaquePointer!
	private var _audio: OpaquePointer!
	private let _audioPtr: UnsafeRawPointer

	private var isVirtualShiftOn = false

	public var clientWidth: Float = 1920
	public var clientHeight: Float = 1080
	private var hasFrame = false
	private var didSetDimensions = false

	public var netProtocol: Int32 = 1
	public var mediaContainer: Int32 = 0
	public var pngCursor: Bool = false
	private let generationLock = NSLock()
	private var currentGeneration = 0
	private var pollGeneration: Int {
		get {
			generationLock.lock()
			defer { generationLock.unlock() }
			return currentGeneration
		}
		set {
			generationLock.lock()
			currentGeneration = newValue
			generationLock.unlock()
		}
	}
	var didSetResolution = false
	var needsInitialPreferences = false
	static let videoReady = Notification.Name("OpenParsecVideoReady")
	let resolutionStatus = ResolutionStatus()
	var resolutionGate = ResolutionGate()
	private(set) var resolutionHost = ""
	private var didReleaseOnConnect = false
	private var capsLock = false

	public var mouseInfo = MouseInfo()
	// when we last told the host where to put the cursor
	private var lastMoveSent: CFTimeInterval = 0
	private var dimsSetAt: CFTimeInterval = 0

	init() {
		os_log("%{public}@", log: sdkLog, "Parsec SDK Version: " + String(ParsecSDKBridge.PARSEC_VER))
		let runtimeVer = ParsecVersion()
		os_log("%{public}@", log: sdkLog, "Parsec SDK binary: \(runtimeVer >> 16).\(runtimeVer & 0xFFFF)")

		ParsecSetLogCallback(
			{ (level, msg, _) in
				guard let msg = msg else { return }
				let line = "[\(level == LOG_DEBUG ? "D" : "I")] \(String(cString: msg))"
				os_log("%{public}@", log: sdkLog, type: level == LOG_DEBUG ? .info : .default, line)
				ConnectionLog.shared.add("sdk \(line)")
				if line.contains("signal_") && line.contains("] = -") {
					let at = Date()
					DispatchQueue.main.async {
						// SDK logs carry no client identifier. Only attribute errors in a single session.
						let workspace = DesktopWorkspace.shared
						guard workspace.split == nil, workspace.windows.isEmpty else { return }
						CParsec.setupError = (line, at)
					}
				}
			}, nil)

		audio_init(&_audio)

		self._audioPtr = UnsafeRawPointer(_audio)

		do {
			let reservedCfg = ["ssHost": "kessel-ws.parsec.app"]
			let json = JSONEncoder()
			var jsonData = try json.encode(reservedCfg)
			jsonData.append(0)
			jsonData.withUnsafeBytes { (jsonStrBPtr: UnsafeRawBufferPointer) in
				guard let jsonStrPtr = jsonStrBPtr.baseAddress else {
					return
				}
				ParsecInit(ParsecSDKBridge.PARSEC_VER, nil, jsonStrPtr, &_parsec)
			}

		} catch {
			print("error: \(error)")
		}

	}

	deinit {
		ParsecDestroy(_parsec)
		audio_destroy(&_audio)
	}

	func connect(_ peerID: String) -> ParsecStatus {
		var decoders = [ParsecDecoder](repeating: ParsecDecoder(), count: 8)
		let count = Int(ParsecGetDecoders(&decoders, UInt32(decoders.count)))
		let list = decoders.prefix(count).map { d -> String in
			var d = d
			return "\(d.index) \(String.fromBuffer(&d.name.0, length: 16).trimmingCharacters(in: CharacterSet(charactersIn: "\0")))\(d.h265 ? " h265" : "")"
		}
		appNote("[decoder] \(list.joined(separator: ", "))")

		var parsecClientCfg = ParsecClientConfig()
		parsecClientCfg.video.0.decoderIndex = 1
		// The hosts screen can have a different size from the streaming pane.
		resolutionHost = peerID
		let initial = SettingsHandler.resolution == .client ? ParsecResolution.host : SettingsHandler.resolution
		parsecClientCfg.video.0.resolutionX = Int32(initial.width)
		parsecClientCfg.video.0.resolutionY = Int32(initial.height)
		parsecClientCfg.video.0.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.video.1.decoderIndex = 1
		parsecClientCfg.video.1.resolutionX = Int32(initial.width)
		parsecClientCfg.video.1.resolutionY = Int32(initial.height)
		parsecClientCfg.video.1.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.mediaContainer = 0
		parsecClientCfg.protocol = 1
		// parsecClientCfg.secret = ""
		parsecClientCfg.pngCursor = false

		self.startBackgroundTask()
		didReleaseOnConnect = false
		didSetDimensions = false

		let status = ParsecClientConnect(_parsec, &parsecClientCfg, NetworkHandler.clinfo?.session_id, peerID)

		if status == PARSEC_OK || status == PARSEC_CONNECTING {
			ParsecBackgroundManager.shared.connectionDidStart()
		}

		return status
	}

	func disconnect() {

		pollGeneration += 1
		// must go before the disconnect, after it the release never reaches the host
		sendReleaseMessage()
		ParsecClientDisconnect(_parsec)
		audio_clear(&_audio)

		ParsecBackgroundManager.shared.connectionDidEnd()
	}

	func reconnect(_ peerID: String) -> ParsecStatus {
		sendReleaseMessage()
		pollGeneration += 1
		didSetResolution = false
		ParsecClientDisconnect(_parsec)
		audio_clear(&_audio)
		audio_hold(false, _audioPtr)
		ParsecBackgroundManager.shared.connectionDidEnd()
		let status = connect(peerID)
		if status != PARSEC_OK && status != PARSEC_CONNECTING {
			ParsecBackgroundManager.shared.connectionDidEnd()
		}
		return status
	}

	func sendReleaseMessage() {
		var msg = ParsecMessage()
		msg.type = MESSAGE_RELEASE
		ParsecClientSendMessage(_parsec, &msg)
		isVirtualShiftOn = false
		DispatchQueue.main.async {
			NotificationCenter.default.post(name: NSNotification.Name("ParsecInputReleased"), object: nil)
		}
	}

	@discardableResult
	func pause(video: Bool = true, audio: Bool = true) -> ParsecStatus {
		let status = ParsecClientPause(_parsec, video, audio)
		if audio {
			audio_hold(true, _audioPtr)
		}
		return status
	}

	@discardableResult
	func resume() -> ParsecStatus {
		audio_hold(false, _audioPtr)
		return ParsecClientPause(_parsec, false, false)
	}

	func getStatus() -> ParsecStatus {

		return ParsecClientGetStatus(_parsec, nil)
	}

	func getStatusEx(_ pcs: inout ParsecClientStatus) -> ParsecStatus {
		let ans = ParsecClientGetStatus(_parsec, &pcs)
		if pcs.decoder.0.width > 0 && pcs.decoder.0.height > 0 {
			self.hostHeight = Float(pcs.decoder.0.height)
			self.hostWidth = Float(pcs.decoder.0.width)
		}

		// the teardown release may not have made it out, this one goes over a socket we know is live
		if ans == PARSEC_OK && !didReleaseOnConnect {
			didReleaseOnConnect = true
			sendReleaseMessage()
		}

		return ans
	}

	func setFrame(_ width: CGFloat, _ height: CGFloat, _ scale: CGFloat) {

		ParsecClientSetDimensions(_parsec, UInt8(DEFAULT_STREAM), UInt32(width), UInt32(height), Float(scale))
		if !didSetDimensions { dimsSetAt = CACurrentMediaTime() }
		didSetDimensions = true

		let oldSize = CGSize(width: CGFloat(clientWidth), height: CGFloat(clientHeight))
		clientWidth = Float(width)
		clientHeight = Float(height)
		guard hasFrame, oldSize.width > 0, oldSize.height > 0 else {
			hasFrame = true
			mouseInfo.mouseX = Int32(width / 2)
			mouseInfo.mouseY = Int32(height / 2)
			return
		}
		let moved = carryCursor(CGPoint(x: CGFloat(mouseInfo.mouseX), y: CGFloat(mouseInfo.mouseY)), from: oldSize, to: CGSize(width: width, height: height))
		mouseInfo.mouseX = Int32(moved.x.rounded())
		mouseInfo.mouseY = Int32(moved.y.rounded())
	}

	private func carryCursor(_ point: CGPoint, from old: CGSize, to new: CGSize) -> CGPoint {
		let host = CGSize(width: CGFloat(hostWidth), height: CGFloat(hostHeight))
		guard host.width > 0, host.height > 0 else {
			return CGPoint(x: point.x * new.width / old.width, y: point.y * new.height / old.height)
		}
		let oldScale = min(old.width / host.width, old.height / host.height)
		let newScale = min(new.width / host.width, new.height / host.height)
		let hostX = (point.x - (old.width - host.width * oldScale) / 2) / oldScale
		let hostY = (point.y - (old.height - host.height * oldScale) / 2) / oldScale
		let x = hostX * newScale + (new.width - host.width * newScale) / 2
		let y = hostY * newScale + (new.height - host.height * newScale) / 2
		return CGPoint(x: min(max(x, 0), new.width), y: min(max(y, 0), new.height))
	}

	// timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
	func renderGLFrame(timeout: UInt32 = 16) {

		ParsecClientGLRenderFrame(_parsec, UInt8(DEFAULT_STREAM), nil, nil, timeout)
	}

	func glDestroy() {
		ParsecClientGLDestroy(_parsec, UInt8(DEFAULT_STREAM))
	}

	func pollFrame(timeout: UInt32, callback: ParsecFrameCallback, opaque: UnsafeRawPointer) -> ParsecStatus {
		ParsecClientPollFrame(_parsec, UInt8(DEFAULT_STREAM), callback, timeout, opaque)
	}

	@discardableResult
	func pollAudio(timeout: UInt32 = 16) -> ParsecStatus { // timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
		return ParsecClientPollAudio(_parsec, audio_cb, timeout, _audioPtr)
	}

	var mousePositionRelative = false

	@discardableResult
	func pollEvent(timeout: UInt32 = 16, sawCursor: inout Bool) -> Bool { // timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
		var e: ParsecClientEvent!
		var _event = ParsecClientEvent()
		var pollSuccess = false
		withUnsafeMutablePointer(to: &_event, {(_eventPtr) in
			pollSuccess = ParsecClientPollEvents(_parsec, timeout, _eventPtr)
			e = _eventPtr.pointee
		})
		if !pollSuccess {
			return ParsecClientGetStatus(_parsec, nil) != PARSEC_OK
		}
		if e.type == CLIENT_EVENT_CURSOR {
			handleCursorEvent(event: e.cursor, sawCursor: &sawCursor)
		} else if e.type == CLIENT_EVENT_USER_DATA {
			handleUserDataEvent(event: e.userData)
		} else if e.type == CLIENT_EVENT_STREAM {
			os_log("%{public}@", log: sdkLog, "[stream] s=\(e.stream.stream) status=\(e.stream.status.rawValue)")
		} else if e.type == CLIENT_EVENT_BLOCKED {
			DispatchQueue.main.async { DataManager.model.isBlocked = true }
		} else if e.type == CLIENT_EVENT_UNBLOCKED {
			DispatchQueue.main.async { DataManager.model.isBlocked = false }
		}
		return false
	}

	func handleUserDataEvent(event: ParsecClientUserDataEvent) {

		let pointer = ParsecGetBuffer(_parsec, event.key)
		if pointer == nil {
			return
		}
		switch event.id {
		case ParsecUserDataType.clipboard.rawValue:
			ClipboardSync.shared.receive(String(cString: pointer!.assumingMemoryBound(to: CChar.self)))
		case 11:
			do {
				let decoder = JSONDecoder()
				let config = try decoder.decode(ParsecUserDataVideoConfig.self, from: Data(bytesNoCopy: pointer!, count: strlen(pointer!), deallocator: .none))
				let videoConfig = config.video.first
				let generation = pollGeneration
				DispatchQueue.main.async {
					guard (CParsec.parsecImpl as? ParsecSDKBridge) === self,
						self.pollGeneration == generation else { return }
					if let cfg = videoConfig {
						if cfg.resolutionX > 0 && cfg.resolutionY > 0 {
							self.resolutionStatus.reported = CGSize(width: cfg.resolutionX, height: cfg.resolutionY)
						}
						DataManager.model.resolutionX = cfg.resolutionX
						DataManager.model.resolutionY = cfg.resolutionY
						DataManager.model.bitrate = cfg.encoderMaxBitrate
						DataManager.model.encoderFPS = cfg.encoderFPS
						DataManager.model.constantFps = cfg.fullFPS
					}
					if !self.didSetResolution {
						self.didSetResolution = true
						if DataManager.model.hostDefaultBitrate == 0 {
							DataManager.model.hostDefaultBitrate = DataManager.model.bitrate
						}
						DataManager.model.constantFps = SettingsHandler.constantFps
						if SettingsHandler.bitrate > 0 {
							DataManager.model.bitrate = SettingsHandler.bitrate
						}
						if SettingsHandler.resolution == .client {
							self.needsInitialPreferences = true
							NotificationCenter.default.post(name: Self.videoReady, object: self)
						} else {
							DataManager.model.resolutionX = SettingsHandler.resolution.width
							DataManager.model.resolutionY = SettingsHandler.resolution.height
							self.updateHostVideoConfig()
						}
					}
				}

			} catch {
				os_log("%{public}@", "error while parsing user data: \(error.localizedDescription)")
			}
		case 12:
			do {
				let decoder = JSONDecoder()
				let config = try decoder.decode(Array<ParsecDisplayConfig>.self, from: Data(bytesNoCopy: pointer!, count: strlen(pointer!), deallocator: .none))
				DispatchQueue.main.async {
					DataManager.model.displayConfigs = config
				}
			} catch {
				os_log("%{public}@", "error while parsing user data: \(error.localizedDescription)")
			}
		default:
			break
		}

		ParsecFree(pointer)

	}

	func handleCursorEvent(event: ParsecClientCursorEvent, sawCursor: inout Bool) {
		let prevHidden = mouseInfo.cursorHidden
		let prevRelative = mouseInfo.mousePositionRelative
		mouseInfo.cursorHidden = event.cursor.hidden
		mouseInfo.mousePositionRelative = event.cursor.relative

		// cursor events are the only time the host tells us where its cursor is, so follow it, a mouse
		// on the host or another guest may have moved it. an event right after our own move is just
		// that move coming back, and before setFrame the sdk has no dims to scale the position with
		let isEcho = CACurrentMediaTime() - lastMoveSent < 0.3
		let settling = CACurrentMediaTime() - dimsSetAt < 1
		// a report at the picture's top left corner carries no position
		let scale = min(clientWidth / hostWidth, clientHeight / hostHeight)
		let atOrigin = abs(Float(event.cursor.positionX) - (clientWidth - hostWidth * scale) / 2) < 1 && abs(Float(event.cursor.positionY) - (clientHeight - hostHeight * scale) / 2) < 1
		if didSetDimensions && !settling && !atOrigin && (prevHidden || prevRelative || !isEcho) && !event.cursor.relative && !event.cursor.hidden {
			let shown = fromFitted(Float(event.cursor.positionX), Float(event.cursor.positionY))
			mouseInfo.mouseX = ParsecSDKBridge.clamp(Int32(shown.x.rounded()), minValue: 0, maxValue: Int32(clientWidth))
			mouseInfo.mouseY = ParsecSDKBridge.clamp(Int32(shown.y.rounded()), minValue: 0, maxValue: Int32(clientHeight))
		}

		if event.cursor.imageUpdate || !sawCursor {
			sawCursor = true
			let imgKey = event.key
			let pointer = ParsecGetBuffer(_parsec, imgKey)
			if pointer == nil {
				return
			}
			let size = event.cursor.size
			let width = event.cursor.width
			let height = event.cursor.height
			guard width > 0, height > 0, Int(size) >= Int(width) * Int(height) * 4 else {
				ParsecFree(pointer)
				return
			}
			mouseInfo.cursorWidth = Int(width)
			mouseInfo.cursorHeight = Int(height)

			mouseInfo.cursorHotX = Int(event.cursor.hotX)
			mouseInfo.cursorHotY = Int(event.cursor.hotY)

			let elmentLength: Int = 4
			let render: CGColorRenderingIntent = CGColorRenderingIntent.defaultIntent
			let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
			let bitmapInfo: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
			if let providerRef = CGDataProvider(data: NSData(bytes: pointer, length: Int(size))),
				let cgimage = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(width) * elmentLength, space: rgbColorSpace, bitmapInfo: bitmapInfo, provider: providerRef, decode: nil, shouldInterpolate: true, intent: render) {
				mouseInfo.cursorImg = cgimage
			}
			ParsecFree(pointer)
		}
	}

	func setMuted(_ muted: Bool) {
		audio_mute(muted, _audioPtr)
	}

	func restartAudio() {
		audio_clear(&_audio)
	}

	func applyConfig() {

		var parsecClientCfg = ParsecClientConfig()

		parsecClientCfg.video.0.decoderIndex = 1
		parsecClientCfg.video.0.resolutionX = 0
		parsecClientCfg.video.0.resolutionY = 0
		parsecClientCfg.video.0.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.video.1.decoderIndex = 1
		parsecClientCfg.video.1.resolutionX = 0
		parsecClientCfg.video.1.resolutionY = 0
		parsecClientCfg.video.1.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.mediaContainer = mediaContainer
		parsecClientCfg.protocol = netProtocol
		// parsecClientCfg.secret = ""
		parsecClientCfg.pngCursor = pngCursor

		ParsecClientSetConfig(_parsec, &parsecClientCfg)
	}

	func sendMouseMessage(_ button: ParsecMouseButton, _ x: Int32, _ y: Int32, _ pressed: Bool) {
		// Send the mouse position
		sendMousePosition(x, y)

		// Send the mouse button state
		var buttonMessage = ParsecMessage()
		buttonMessage.type = MESSAGE_MOUSE_BUTTON
		buttonMessage.mouseButton.button = button
		buttonMessage.mouseButton.pressed = pressed
		ParsecClientSendMessage(_parsec, &buttonMessage)
	}

	func sendMouseClickMessage(_ button: ParsecMouseButton, _ pressed: Bool) {
		var buttonMessage = ParsecMessage()
		buttonMessage.type = MESSAGE_MOUSE_BUTTON
		buttonMessage.mouseButton.button = button
		buttonMessage.mouseButton.pressed = pressed
		ParsecClientSendMessage(_parsec, &buttonMessage)
	}

	func sendMouseDelta(_ dx: Int32, _ dy: Int32) {
		if mouseInfo.mousePositionRelative {
			sendMouseRelativeMove(dx, dy)
		} else {
			sendMousePosition(mouseInfo.mouseX + dx, mouseInfo.mouseY + dy)
		}

	}
	static func clamp<T>(_ value: T, minValue: T, maxValue: T) -> T where T: Comparable {
		return min(max(value, minValue), maxValue)
	}

	private func toFitted(_ x: Float, _ y: Float) -> (x: Float, y: Float) {
		guard SettingsHandler.primaryVideoScaling != .fit, hostWidth > 0, hostHeight > 0 else { return (x, y) }
		let p = CursorPositionHelper.picture()
		let fit = min(clientWidth / hostWidth, clientHeight / hostHeight)
		return ((x - p.x) / p.sx * fit + (clientWidth - hostWidth * fit) / 2, (y - p.y) / p.sy * fit + (clientHeight - hostHeight * fit) / 2)
	}

	private func fromFitted(_ x: Float, _ y: Float) -> (x: Float, y: Float) {
		guard SettingsHandler.primaryVideoScaling != .fit, hostWidth > 0, hostHeight > 0 else { return (x, y) }
		let p = CursorPositionHelper.picture()
		let fit = min(clientWidth / hostWidth, clientHeight / hostHeight)
		return ((x - (clientWidth - hostWidth * fit) / 2) / fit * p.sx + p.x, (y - (clientHeight - hostHeight * fit) / 2) / fit * p.sy + p.y)
	}

	func sendMousePosition(_ x: Int32, _ y: Int32) {
		lastMoveSent = CACurrentMediaTime()
		mouseInfo.mouseX = ParsecSDKBridge.clamp(x, minValue: 0, maxValue: Int32(self.clientWidth))
		mouseInfo.mouseY = ParsecSDKBridge.clamp(y, minValue: 0, maxValue: Int32(self.clientHeight))
		var motionMessage = ParsecMessage()
		motionMessage.type = MESSAGE_MOUSE_MOTION
		let sdk = toFitted(Float(x), Float(y))
		motionMessage.mouseMotion.x = Int32(sdk.x.rounded())
		motionMessage.mouseMotion.y = Int32(sdk.y.rounded())
		ParsecClientSendMessage(_parsec, &motionMessage)
	}

	func sendMouseRelativeMove(_ dx: Int32, _ dy: Int32) {
		var motionMessage = ParsecMessage()
		motionMessage.type = MESSAGE_MOUSE_MOTION
		motionMessage.mouseMotion.x = dx
		motionMessage.mouseMotion.y = dy
		motionMessage.mouseMotion.relative = true
		ParsecClientSendMessage(_parsec, &motionMessage)
	}

	func getKeyCodeByText(text: String) -> (ParsecKeycode?, Bool) {
		var keyCode: ParsecKeycode?
		var useShift = false
		if text.count == 1 {
			let char = Character(text)
			if char.isLetter || char.isNumber {
				keyCode = KeyCodeTranslators.parsecKeyCodeTranslator(text.uppercased())
				if char.isUppercase {
					useShift = true
				}
			} else if char.isNewline {
				keyCode = ParsecKeycode(40)
			} else if char.isWhitespace {
				keyCode = ParsecKeycode(44)
			} else {
				let (keycodeRaw, keyMod) = KeyCodeTranslators.getParsecKeycode(for: text)
				if keycodeRaw != -1 {
					keyCode = ParsecKeycode(UInt32(keycodeRaw))
					if keyMod {
						useShift = true
					}
				}
			}
		} else {
			keyCode = KeyCodeTranslators.parsecKeyCodeTranslator(text)
		}

		return (keyCode, useShift)
	}

	func sendVirtualKeyboardInput(text: String) {
		let (keyCode, useShift) = getKeyCodeByText(text: text)

		guard let keyCode else {
			return
		}
		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		let sendShift = !isVirtualShiftOn && useShift
		if sendShift {
			keyboardMessagePress.keyboard = ParsecKeyboardMessage(code: KEY_LSHIFT, mod: MOD_NONE, pressed: true, __pad: (0, 0, 0))
			ParsecClientSendMessage(_parsec, &keyboardMessagePress)
		}
		keyboardMessagePress.keyboard = ParsecKeyboardMessage(code: keyCode, mod: MOD_NONE, pressed: true, __pad: (0, 0, 0))
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)

		// add release delay in case some games ignore instant key release
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
			var release = ParsecMessage()
			release.type = MESSAGE_KEYBOARD
			release.keyboard = ParsecKeyboardMessage(code: keyCode, mod: MOD_NONE, pressed: false, __pad: (0, 0, 0))
			ParsecClientSendMessage(self._parsec, &release)
			if sendShift {
				release.keyboard = ParsecKeyboardMessage(code: KEY_LSHIFT, mod: MOD_NONE, pressed: false, __pad: (0, 0, 0))
				ParsecClientSendMessage(self._parsec, &release)
			}
		}
	}

	func sendVirtualKeyboardInput(text: String, isOn: Bool) {
		let (keyCode, _) = getKeyCodeByText(text: text)

		guard let keyCode else {
			return
		}

		if keyCode.rawValue == 225 {
			isVirtualShiftOn = isOn
		}

		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.pressed = isOn
		keyboardMessagePress.keyboard.code = keyCode
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)

	}

	func sendKeyboardMessage(event: KeyBoardKeyEvent) {
		if event.input == nil {
			return
		}

		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.code = ParsecKeycode(UInt32(KeyCodeTranslators.uiKeyCodeToInt(key: event.input?.keyCode ?? UIKeyboardHIDUsage.keyboardErrorUndefined)))
		keyboardMessagePress.keyboard.pressed = event.isPressBegin
		capsLock = event.input?.modifierFlags.contains(.alphaShift) == true
		keyboardMessagePress.keyboard.mod = capsLock ? MOD_CAPS : MOD_NONE
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)
	}

	func sendKeyboardMessage(keyCode: UInt32, pressed: Bool)
	{
		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.code = ParsecKeycode(keyCode)
		keyboardMessagePress.keyboard.pressed = pressed
		keyboardMessagePress.keyboard.mod = capsLock ? MOD_CAPS : MOD_NONE
		ParsecClientSendMessage(_parsec, &keyboardMessagePress)
	}
	
	func sendGameControllerButtonMessage(controllerId: UInt32, _ button:ParsecGamepadButton, pressed: Bool)
	{
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_BUTTON
		pmsg.gamepadButton.id = controllerId
		pmsg.gamepadButton.button = button
		pmsg.gamepadButton.pressed = pressed
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	/*static func sendGameControllerTriggerButtonMessage(controllerId: UInt32, _ button:ParsecGamepadAxis, pressed: Bool)
	{
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_AXIS
		pmsg.gamepadAxis.id = controllerId
		pmsg.gamepadAxis.button = button
		pmsg.gamepadAxis.pressed = pressed
		ParsecClientSendMessage(_parsec, &pmsg)
	}*/

	func sendGameControllerAxisMessage(controllerId: UInt32, _ button: ParsecGamepadAxis, _ value: Int16) {
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_AXIS
		pmsg.gamepadAxis.id = controllerId
		pmsg.gamepadAxis.axis = button
		pmsg.gamepadAxis.value = value
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	func sendGameControllerStateMessage(controllerId: UInt32, buttons: UInt16, thumbLX: Int16, thumbLY: Int16, thumbRX: Int16, thumbRY: Int16, leftTrigger: UInt8, rightTrigger: UInt8) {
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_STATE
		pmsg.gamepadState.id = controllerId
		pmsg.gamepadState.buttons = buttons
		pmsg.gamepadState.thumbLX = thumbLX
		pmsg.gamepadState.thumbLY = thumbLY
		pmsg.gamepadState.thumbRX = thumbRX
		pmsg.gamepadState.thumbRY = thumbRY
		pmsg.gamepadState.leftTrigger = leftTrigger
		pmsg.gamepadState.rightTrigger = rightTrigger
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	func sendGameControllerUnplugMessage(controllerId: UInt32) {
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_UNPLUG
		pmsg.gamepadUnplug.id = controllerId
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	func sendWheelMsg(x: Int32, y: Int32) {
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_MOUSE_WHEEL
		pmsg.mouseWheel.x = x
		pmsg.mouseWheel.y = y
		ParsecClientSendMessage(_parsec, &pmsg)
	}

	func startBackgroundTask() {

		pollGeneration += 1
		let generation = pollGeneration

		let audio = DispatchWorkItem { [weak self] in
			while let self = self, self.pollGeneration == generation {
				if self.pollAudio() == PARSEC_NOT_RUNNING {
					usleep(50_000)
				}
			}
		}

		let event = DispatchWorkItem { [weak self] in
			var sawCursor = false
			while let self = self, self.pollGeneration == generation {
				if self.pollEvent(sawCursor: &sawCursor) {
					usleep(50_000)
				}
			}
		}

		DispatchQueue.global().async(execute: audio)
		DispatchQueue.global().async(execute: event)
	}

	func sendUserData(type: ParsecUserDataType, message: Data) {
        var nullTerminatedMessage = message
        nullTerminatedMessage.append(0)
		nullTerminatedMessage.withUnsafeBytes { ptr in
			let ptr2 = ptr.baseAddress?.assumingMemoryBound(to: CChar.self)
			ParsecClientSendUserData(_parsec, type.rawValue, ptr2)
		}
	}

	func updateHostVideoConfig() {
		needsInitialPreferences = false
		var videoConfig = ParsecUserDataVideoConfig()
		videoConfig.video[0].resolutionX = DataManager.model.resolutionX
		videoConfig.video[0].resolutionY = DataManager.model.resolutionY
		videoConfig.video[0].encoderMaxBitrate = DataManager.model.bitrate
		videoConfig.video[0].encoderFPS = SettingsHandler.frameRate
		videoConfig.video[0].fullFPS = DataManager.model.constantFps
		videoConfig.video[0].output = DataManager.model.output
		let encoder = JSONEncoder()
		let data = try! encoder.encode(videoConfig)
		sendUserData(type: .setVideoConfig, message: data)
	}
}
