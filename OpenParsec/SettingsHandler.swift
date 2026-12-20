import Foundation
import SwiftUI
import UIKit
import Darwin

extension Notification.Name {
	static let resolutionIntervalChanged = Notification.Name("OpenParsec.resolutionIntervalChanged")
}

final class SettingsStore: ObservableObject {
	static let shared = SettingsStore()
	private let defaults = UserDefaults.standard
	private let resolutionIntervalLock = NSLock()

	private init() {
		defaults.register(defaults: [
			"rendererChoice": RendererType.metal.rawValue,
			"resolution": ParsecResolution.client.rawValue,
			"resolutionInterval": 5,
			"adaptiveFullscreen": true,
			"bitrate": 0,
			"decoder": DecoderPref.h264.rawValue,
			"videoScaling": VideoScaling.fit.rawValue,
			"cursorMode": CursorMode.touchpad.rawValue,
			"cursorMomentum": true,
			"tapToDrag": false,
			"cursorScale": 0.5,
			"mouseSensitivity": 1.0,
			"optionAsCommand": false,
			"koreanKeyboard": false,
			"koreanBacktick": false,
			"capsEscapeFn": false,
			"menuSwipeEdge": MenuSwipeEdge.off.rawValue,
			"noOverlay": false,
			"hideStatusBar": true,
			"rightClickPosition": RightClickPosition.firstFinger.rawValue,
			"reverseScrollDirection": false,
			"legacyGamepadInput": false,
			"scrollSensitivity": 1.5,
			"preferredFramesPerSecond": 60,
			"showKeyboardButton": true,
			"alwaysShowStatus": false,
			"showRenderStats": false,
			"enablePiP": false,
			"startMuted": false,
			"backgroundAudio": false,
			"clipboardSync": false,
			"autoReconnectEnabled": true,
			"errorPrompts": false,
			"showConnectionLog": true,
			"autoConnectOnLaunch": false,
			"savedZoomEnabled": false,
			"savedConstantFps": false
		])
		// values saved back when saving was off would now always apply
		if defaults.object(forKey: "saveSessionSettings") as? Bool == false {
			defaults.set(false, forKey: "savedZoomEnabled")
			defaults.set(false, forKey: "savedConstantFps")
		}
		defaults.removeObject(forKey: "saveSessionSettings")
	}

	private func store(_ value: Any, _ key: String) {
		objectWillChange.send()
		defaults.set(value, forKey: key)
	}

	var renderer: RendererType {
		get { RendererType(rawValue: defaults.integer(forKey: "rendererChoice")) ?? .metal }
		set { store(newValue.rawValue, "rendererChoice") }
	}

	var resolution: ParsecResolution {
		get { ParsecResolution(rawValue: defaults.string(forKey: "resolution") ?? "") ?? .client }
		set { store(newValue.rawValue, "resolution") }
	}

	var adaptiveFullscreen: Bool {
		get { defaults.bool(forKey: "adaptiveFullscreen") }
		set { store(newValue, "adaptiveFullscreen") }
	}

	var defaultResolutionInterval: Int {
		get {
			resolutionIntervalLock.lock()
			defer { resolutionIntervalLock.unlock() }
			return min(60, max(0, defaults.integer(forKey: "resolutionInterval")))
		}
		set {
			let seconds = min(60, max(0, newValue))
			resolutionIntervalLock.lock()
			guard defaults.integer(forKey: "resolutionInterval") != seconds else {
				resolutionIntervalLock.unlock()
				return
			}
			defaults.set(seconds, forKey: "resolutionInterval")
			resolutionIntervalLock.unlock()
			publishResolutionIntervalChange()
		}
	}

	func resolutionIntervalOverride(for hostID: String) -> Int? {
		resolutionIntervalLock.lock()
		defer { resolutionIntervalLock.unlock() }
		guard let seconds = (defaults.dictionary(forKey: "resolutionIntervalOverrides") as? [String: Int])?[hostID] else { return nil }
		return min(60, max(0, seconds))
	}

	func setResolutionIntervalOverride(_ seconds: Int?, for hostID: String) {
		guard !hostID.isEmpty else { return }
		let seconds = seconds.map { min(60, max(0, $0)) }
		resolutionIntervalLock.lock()
		var overrides = defaults.dictionary(forKey: "resolutionIntervalOverrides") as? [String: Int] ?? [:]
		guard overrides[hostID] != seconds else {
			resolutionIntervalLock.unlock()
			return
		}
		overrides[hostID] = seconds
		defaults.set(overrides, forKey: "resolutionIntervalOverrides")
		resolutionIntervalLock.unlock()
		publishResolutionIntervalChange()
	}

	func resolutionInterval(for hostID: String) -> TimeInterval {
		resolutionIntervalLock.lock()
		defer { resolutionIntervalLock.unlock() }
		let overrides = defaults.dictionary(forKey: "resolutionIntervalOverrides") as? [String: Int] ?? [:]
		let seconds = overrides[hostID] ?? defaults.integer(forKey: "resolutionInterval")
		return TimeInterval(min(60, max(0, seconds)))
	}

	private func publishResolutionIntervalChange() {
		let notify = { [self] in
			objectWillChange.send()
			NotificationCenter.default.post(name: .resolutionIntervalChanged, object: nil)
		}
		if Thread.isMainThread { notify() } else { DispatchQueue.main.async(execute: notify) }
	}

	var bitrate: Int {
		get { defaults.integer(forKey: "bitrate") }
		set { store(newValue, "bitrate") }
	}

	var decoder: DecoderPref {
		get { DecoderPref(rawValue: defaults.integer(forKey: "decoder")) ?? .h264 }
		set { store(newValue.rawValue, "decoder") }
	}

	var videoScaling: VideoScaling {
		get { VideoScaling(rawValue: defaults.integer(forKey: "videoScaling")) ?? .fit }
		set { store(newValue.rawValue, "videoScaling") }
	}

	var cursorMode: CursorMode {
		get { CursorMode(rawValue: defaults.integer(forKey: "cursorMode")) ?? .touchpad }
		set { store(newValue.rawValue, "cursorMode") }
	}

	var cursorMomentum: Bool {
		get { defaults.bool(forKey: "cursorMomentum") }
		set { store(newValue, "cursorMomentum") }
	}

	var tapToDrag: Bool {
		get { defaults.bool(forKey: "tapToDrag") }
		set { store(newValue, "tapToDrag") }
	}

	var cursorScale: Double {
		get { defaults.double(forKey: "cursorScale") }
		set { store(newValue, "cursorScale") }
	}

	var mouseSensitivity: Double {
		get { defaults.double(forKey: "mouseSensitivity") }
		set { store(newValue, "mouseSensitivity") }
	}

	var optionAsCommand: Bool {
		get { defaults.bool(forKey: "optionAsCommand") }
		set { store(newValue, "optionAsCommand") }
	}

	var koreanKeyboard: Bool {
		get { defaults.bool(forKey: "koreanKeyboard") }
		set { store(newValue, "koreanKeyboard") }
	}

	var koreanBacktick: Bool {
		get { defaults.bool(forKey: "koreanBacktick") }
		set { store(newValue, "koreanBacktick") }
	}

	var capsEscapeFn: Bool {
		get { defaults.bool(forKey: "capsEscapeFn") }
		set { store(newValue, "capsEscapeFn") }
	}

	var menuSwipeEdge: MenuSwipeEdge {
		get { MenuSwipeEdge(rawValue: defaults.integer(forKey: "menuSwipeEdge")) ?? .off }
		set { store(newValue.rawValue, "menuSwipeEdge") }
	}

	var noOverlay: Bool {
		get { defaults.bool(forKey: "noOverlay") }
		set { store(newValue, "noOverlay") }
	}

	var hideStatusBar: Bool {
		get { defaults.bool(forKey: "hideStatusBar") }
		set { store(newValue, "hideStatusBar") }
	}

	var rightClickPosition: RightClickPosition {
		get { RightClickPosition(rawValue: defaults.integer(forKey: "rightClickPosition")) ?? .firstFinger }
		set { store(newValue.rawValue, "rightClickPosition") }
	}

	var reverseScrollDirection: Bool {
		get { defaults.bool(forKey: "reverseScrollDirection") }
		set { store(newValue, "reverseScrollDirection") }
	}

	var legacyGamepadInput: Bool {
		get { defaults.bool(forKey: "legacyGamepadInput") }
		set { store(newValue, "legacyGamepadInput") }
	}

	var scrollSensitivity: Double {
		get { defaults.double(forKey: "scrollSensitivity") }
		set { store(newValue, "scrollSensitivity") }
	}

	var preferredFramesPerSecond: Int { // 0 = use device max (ProMotion)
		get { defaults.integer(forKey: "preferredFramesPerSecond") }
		set { store(newValue, "preferredFramesPerSecond") }
	}

	var showKeyboardButton: Bool {
		get { defaults.bool(forKey: "showKeyboardButton") }
		set { store(newValue, "showKeyboardButton") }
	}

	var alwaysShowStatus: Bool {
		get { defaults.bool(forKey: "alwaysShowStatus") }
		set { store(newValue, "alwaysShowStatus") }
	}

	var showRenderStats: Bool {
		get { defaults.bool(forKey: "showRenderStats") }
		set { store(newValue, "showRenderStats") }
	}

	var enablePiP: Bool {
		get { defaults.bool(forKey: "enablePiP") }
		set { store(newValue, "enablePiP") }
	}

	var startMuted: Bool {
		get { defaults.bool(forKey: "startMuted") }
		set { store(newValue, "startMuted") }
	}

	var backgroundAudio: Bool {
		get { defaults.bool(forKey: "backgroundAudio") }
		set { store(newValue, "backgroundAudio") }
	}

	var clipboardSync: Bool {
		get { defaults.bool(forKey: "clipboardSync") }
		set { store(newValue, "clipboardSync") }
	}

	var autoReconnect: Bool {
		get { defaults.bool(forKey: "autoReconnectEnabled") }
		set { store(newValue, "autoReconnectEnabled") }
	}

	var errorPrompts: Bool {
		get { defaults.bool(forKey: "errorPrompts") }
		set { store(newValue, "errorPrompts") }
	}

	var showConnectionLog: Bool {
		get { defaults.bool(forKey: "showConnectionLog") }
		set { store(newValue, "showConnectionLog") }
	}

	var autoConnectOnLaunch: Bool {
		get { defaults.bool(forKey: "autoConnectOnLaunch") }
		set { store(newValue, "autoConnectOnLaunch") }
	}

	var zoomEnabled: Bool {
		get { defaults.bool(forKey: "savedZoomEnabled") }
		set { store(newValue, "savedZoomEnabled") }
	}

	var constantFps: Bool {
		get { defaults.bool(forKey: "savedConstantFps") }
		set { store(newValue, "savedConstantFps") }
	}
}

enum AdaptiveDisplay {
	static let isDuo: Bool = {
		#if targetEnvironment(simulator)
		let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
		#else
		var system = utsname()
		guard uname(&system) == 0 else { return false }
		let model = withUnsafePointer(to: &system.machine) {
			String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
		}
		#endif
		return model == "iPhone19,4"
	}()

	static var enabled: Bool {
		get { isDuo && SettingsStore.shared.adaptiveFullscreen }
		set { SettingsStore.shared.adaptiveFullscreen = newValue }
	}

	static func innerPixels(_ window: UIWindow?) -> CGSize? {
		guard isDuo, let scene = window?.windowScene,
			  scene.session.role == .windowApplication else { return nil }
		// Read the scene's physical display on every call. Split View changes the
		// window size, while native bounds continue to identify the inner panel.
		let native = scene.screen.nativeBounds.size
		let landscape = CGSize(width: max(native.width, native.height), height: min(native.width, native.height))
		guard landscape == CGSize(width: 2670, height: 1878) else { return nil }
		return landscape
	}

	private static let fullscreenLock = NSLock()
	private static let fullscreenKey = "adaptiveFullscreenHosts"

	static func fullscreen(_ hostID: String) -> Bool {
		fullscreenLock.lock()
		defer { fullscreenLock.unlock() }
		let preferences = UserDefaults.standard.dictionary(forKey: fullscreenKey) as? [String: Bool] ?? [:]
		return preferences[hostID] ?? true
	}

	static func setFullscreen(_ value: Bool, _ hostID: String) {
		guard !hostID.isEmpty else { return }
		fullscreenLock.lock()
		defer { fullscreenLock.unlock() }
		var preferences = UserDefaults.standard.dictionary(forKey: fullscreenKey) as? [String: Bool] ?? [:]
		preferences[hostID] = value
		UserDefaults.standard.set(preferences, forKey: fullscreenKey)
	}
}

struct SettingsHandler {
	private static let primaryViewportLock = NSLock()
	private static var primaryAdaptiveViewport = false

	static func configurePrimaryViewport(adaptive: Bool) {
		primaryViewportLock.lock()
		primaryAdaptiveViewport = adaptive
		primaryViewportLock.unlock()
	}

	static var primaryVideoScaling: VideoScaling {
		primaryViewportLock.lock()
		let adaptive = primaryAdaptiveViewport
		primaryViewportLock.unlock()
		return adaptive ? .fit : videoScaling
	}

	static var renderer: RendererType { get { SettingsStore.shared.renderer } set { SettingsStore.shared.renderer = newValue } }
	static var resolution: ParsecResolution { get { SettingsStore.shared.resolution } set { SettingsStore.shared.resolution = newValue } }
	static func resolutionInterval(for hostID: String) -> TimeInterval { SettingsStore.shared.resolutionInterval(for: hostID) }
	static var bitrate: Int { get { SettingsStore.shared.bitrate } set { SettingsStore.shared.bitrate = newValue } }
	static var decoder: DecoderPref { get { SettingsStore.shared.decoder } set { SettingsStore.shared.decoder = newValue } }
	static var videoScaling: VideoScaling { get { SettingsStore.shared.videoScaling } set { SettingsStore.shared.videoScaling = newValue } }
	static var cursorMode: CursorMode { get { SettingsStore.shared.cursorMode } set { SettingsStore.shared.cursorMode = newValue } }
	static var cursorMomentum: Bool { get { SettingsStore.shared.cursorMomentum } set { SettingsStore.shared.cursorMomentum = newValue } }
	static var tapToDrag: Bool { get { SettingsStore.shared.tapToDrag } set { SettingsStore.shared.tapToDrag = newValue } }
	static var cursorScale: Double { get { SettingsStore.shared.cursorScale } set { SettingsStore.shared.cursorScale = newValue } }
	static var mouseSensitivity: Double { get { SettingsStore.shared.mouseSensitivity } set { SettingsStore.shared.mouseSensitivity = newValue } }
	static var optionAsCommand: Bool { get { SettingsStore.shared.optionAsCommand } set { SettingsStore.shared.optionAsCommand = newValue } }
	static var koreanKeyboard: Bool { get { SettingsStore.shared.koreanKeyboard } set { SettingsStore.shared.koreanKeyboard = newValue } }
	static var koreanBacktick: Bool { get { SettingsStore.shared.koreanBacktick } set { SettingsStore.shared.koreanBacktick = newValue } }
	static var capsEscapeFn: Bool { get { SettingsStore.shared.capsEscapeFn } set { SettingsStore.shared.capsEscapeFn = newValue } }
	static var menuSwipeEdge: MenuSwipeEdge { get { SettingsStore.shared.menuSwipeEdge } set { SettingsStore.shared.menuSwipeEdge = newValue } }
	static var noOverlay: Bool { get { SettingsStore.shared.noOverlay } set { SettingsStore.shared.noOverlay = newValue } }
	static var hideStatusBar: Bool { get { SettingsStore.shared.hideStatusBar } set { SettingsStore.shared.hideStatusBar = newValue } }
	static var rightClickPosition: RightClickPosition { get { SettingsStore.shared.rightClickPosition } set { SettingsStore.shared.rightClickPosition = newValue } }
	static var reverseScrollDirection: Bool { get { SettingsStore.shared.reverseScrollDirection } set { SettingsStore.shared.reverseScrollDirection = newValue } }
	static var legacyGamepadInput: Bool { get { SettingsStore.shared.legacyGamepadInput } set { SettingsStore.shared.legacyGamepadInput = newValue } }
	static var scrollSensitivity: Double { get { SettingsStore.shared.scrollSensitivity } set { SettingsStore.shared.scrollSensitivity = newValue } }
	static var preferredFramesPerSecond: Int { get { SettingsStore.shared.preferredFramesPerSecond } set { SettingsStore.shared.preferredFramesPerSecond = newValue } }
	static var frameRate: Int {
		let requested = preferredFramesPerSecond
		if requested != 0 { return requested }
		return ParsecBackgroundManager.shared.sessionWindow?.screen.maximumFramesPerSecond ?? 60
	}
	static var showKeyboardButton: Bool { get { SettingsStore.shared.showKeyboardButton } set { SettingsStore.shared.showKeyboardButton = newValue } }
	static var alwaysShowStatus: Bool { get { SettingsStore.shared.alwaysShowStatus } set { SettingsStore.shared.alwaysShowStatus = newValue } }
	static var showRenderStats: Bool { get { SettingsStore.shared.showRenderStats } set { SettingsStore.shared.showRenderStats = newValue } }
	static var enablePiP: Bool { get { SettingsStore.shared.enablePiP } set { SettingsStore.shared.enablePiP = newValue } }
	static var startMuted: Bool { get { SettingsStore.shared.startMuted } set { SettingsStore.shared.startMuted = newValue } }
	static var backgroundAudio: Bool { get { SettingsStore.shared.backgroundAudio } set { SettingsStore.shared.backgroundAudio = newValue } }
	static var clipboardSync: Bool { get { SettingsStore.shared.clipboardSync } set { SettingsStore.shared.clipboardSync = newValue } }
	static var autoReconnect: Bool { get { SettingsStore.shared.autoReconnect } set { SettingsStore.shared.autoReconnect = newValue } }
	static var errorPrompts: Bool { get { SettingsStore.shared.errorPrompts } set { SettingsStore.shared.errorPrompts = newValue } }
	static var showConnectionLog: Bool { get { SettingsStore.shared.showConnectionLog } set { SettingsStore.shared.showConnectionLog = newValue } }
	static var autoConnectOnLaunch: Bool { get { SettingsStore.shared.autoConnectOnLaunch } set { SettingsStore.shared.autoConnectOnLaunch = newValue } }
	static var zoomEnabled: Bool { get { SettingsStore.shared.zoomEnabled } set { SettingsStore.shared.zoomEnabled = newValue } }
	static var constantFps: Bool { get { SettingsStore.shared.constantFps } set { SettingsStore.shared.constantFps = newValue } }
}
