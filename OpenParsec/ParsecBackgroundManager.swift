import UIKit
import AVFoundation
import GLKit
import ParsecSDK

protocol RenderLoop: AnyObject {
	var isPaused: Bool { get set }
}

extension GLKViewController: RenderLoop {}

class ParsecBackgroundManager {
	static let shared = ParsecBackgroundManager()

	private(set) var hasActiveConnection = false
	private(set) var endedByUser = false
	private(set) var lastPeerId: String? {
		didSet { UserDefaults.standard.set(lastPeerId, forKey: "lastConnectedPeerId") }
	}
	private(set) var resumeOnLaunch: Bool {
		get { UserDefaults.standard.bool(forKey: "resumeLastHost") }
		set { UserDefaults.standard.set(newValue, forKey: "resumeLastHost") }
	}
	var lastHostname: String? {
		didSet {
			UserDefaults.standard.set(lastHostname, forKey: "lastConnectedHostname")
			updateShortcut()
			updateSuggestion()
		}
	}
	private var didDisconnectDueToBackground = false
	private(set) var isReconnecting = false
	var reconnectAttempts = 0
	var reconnectStartTime = Date()
	var resumedAt: Date?
	var isPaused = false
	private var holdTask: UIBackgroundTaskIdentifier = .invalid
	private var audioCheck: Timer?
	var streamMuted = false
	private var backgroundAt: Date?
	private var endedInBackground = false
	var onResumeEndedSession: (() -> Void)?
	var onEndedInBackground: (() -> Void)?
	var onNextFrame: (() -> Void)?
	var onRendererFallback: (() -> Void)?
	weak var glkViewController: RenderLoop?
	weak var sessionWindow: UIWindow?

	var onShouldReconnect: ((String) -> Void)?
	var onShortcutReconnect: (() -> Void)?
	var reconnectPending = false
	static let reconnectShortcut = "reconnect"
	var onShouldDisconnect: (() -> Void)?
	static let reconnectActivity = "com.aigch.OpenParsec.reconnect"
	private var suggestion: NSUserActivity?

	var isMarkedForReconnect: Bool {
		return didDisconnectDueToBackground || isReconnecting
	}

	var isPiPActive: Bool {
		if #available(iOS 15.0, *) {
			return PictureInPictureManager.shared.isPiPActive
		}
		return false
	}

	private init() {
		lastPeerId = UserDefaults.standard.string(forKey: "lastConnectedPeerId")
		lastHostname = UserDefaults.standard.string(forKey: "lastConnectedHostname")
		NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
			self?.audioInterrupted(note)
		}
	}

	private func audioInterrupted(_ note: Notification) {
		guard hasActiveConnection, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
		if type == .began {
			appNote("[audio] interrupted")
			return
		}
		appNote("[audio] interruption ended, restarting the audio")
		try? AVAudioSession.sharedInstance().setActive(true)
		CParsec.restartAudio()
	}

	func updateShortcut() {
		UIApplication.shared.shortcutItems = lastHostname.map { [UIApplicationShortcutItem(type: Self.reconnectShortcut, localizedTitle: "Reconnect to \($0)", localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: "arrow.clockwise"), userInfo: nil)] }
	}

	private func updateSuggestion() {
		suggestion?.invalidate()
		suggestion = nil
		guard let host = lastHostname else {
			NSUserActivity.deleteSavedUserActivities(withPersistentIdentifiers: [Self.reconnectActivity]) { }
			return
		}
		let activity = NSUserActivity(activityType: Self.reconnectActivity)
		activity.title = "Reconnect to \(host)"
		activity.isEligibleForPrediction = true
		activity.persistentIdentifier = Self.reconnectActivity
		activity.becomeCurrent()
		suggestion = activity
	}

	func connectionDidStart() {
		hasActiveConnection = true
		didDisconnectDueToBackground = false
		isReconnecting = false
		isPaused = false
	}

	func connectionDidGoLive(peerId: String, hostname: String) {
		endedByUser = false
		lastPeerId = peerId
		lastHostname = hostname
		resumeOnLaunch = true
	}

	func connectionDidEnd() {
		hasActiveConnection = false
		isPaused = false
	}

	func sceneWillResignActive() {
	}

	func sceneDidBecomeActive() {
		audioCheck?.invalidate()
		audioCheck = nil
		// Takes priority over isPiPActive check because stopPiP() is async
		if didDisconnectDueToBackground, let peerId = lastPeerId {
			didDisconnectDueToBackground = false
			isReconnecting = true

			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
				self?.onShouldReconnect?(peerId)
			}
		}
	}

	func sceneDidEnterBackground() {
		if hasActiveConnection && !isPaused {
			var pipAttempted = false
			if #available(iOS 15.0, *) {
				pipAttempted = isPiPActive || PictureInPictureManager.shared.isStarting
			}
			if !pipAttempted {
				didDisconnectDueToBackground = true
			}
		}
	}

	func pauseInBackground(hold: Bool) {
		glkViewController?.isPaused = true
		CParsec.sendReleaseMessage()
		isPaused = true
		if hold && SettingsHandler.backgroundAudio && !streamMuted {
			keepAudioInBackground()
		} else {
			CParsec.pause()
			if hold { holdSessionInBackground() }
		}
	}

	private func keepAudioInBackground() {
		CParsec.pause(video: true, audio: false)
		try? AVAudioSession.sharedInstance().setActive(true)
		if backgroundAt == nil { backgroundAt = Date() }
		var failingSince: Date?
		audioCheck?.invalidate()
		audioCheck = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
			var pcs = ParsecClientStatus()
			let status = CParsec.getStatusEx(&pcs)
			let decodeError = (DECODE_ERR_BUFFER.rawValue...DECODE_ERR_INIT.rawValue).contains(status.rawValue)
			if (status == PARSEC_OK || decodeError) && !pcs.networkFailure {
				failingSince = nil
				return
			}
			if failingSince == nil { failingSince = Date() }
			if (status != PARSEC_OK && !decodeError) || Date().timeIntervalSince(failingSince!) >= 10 {
				self?.endSessionInBackground("the stream stopped while its audio played")
			}
		}
		appNote("[background] audio stays on, video paused")
	}

	func holdSessionInBackground() {
		guard holdTask == .invalid else { return }
		backgroundAt = Date()
		holdTask = UIApplication.shared.beginBackgroundTask(withName: "stream") { [weak self] in
			self?.endSessionInBackground("background time ran out")
		}
		guard holdTask != .invalid else {
			endSessionInBackground("no background time")
			return
		}
		appNote("[background] holding stream")
	}

	private func endSessionInBackground(_ reason: String) {
		if hasActiveConnection && !endedInBackground {
			appNote("[background] \(reason), ending stream")
			CParsec.disconnect()
			isPaused = true
			endedInBackground = true
			onEndedInBackground?()
			RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
			for scene in UIApplication.shared.connectedScenes {
				UIApplication.shared.requestSceneSessionRefresh(scene.session)
			}
		}
		endHoldTask()
	}

	private func endHoldTask() {
		audioCheck?.invalidate()
		audioCheck = nil
		guard holdTask != .invalid else { return }
		UIApplication.shared.endBackgroundTask(holdTask)
		holdTask = .invalid
	}

	func sceneWillEnterForeground() {
		guard backgroundAt != nil else { return }
		backgroundAt = nil
		endHoldTask()
		if endedInBackground {
			endedInBackground = false
			isPaused = false
			appNote("[foreground] stream ended in the background")
			glkViewController?.isPaused = false
			onResumeEndedSession?()
		} else if hasActiveConnection {
			appNote("[foreground] stream held, resuming")
		}
	}

	func markForReconnect() {
		guard lastPeerId != nil else { return }
		didDisconnectDueToBackground = true
	}

	func endSession() {
		didDisconnectDueToBackground = false
		endedByUser = true
		endedInBackground = false
		isReconnecting = false
		reconnectAttempts = 0
		resumeOnLaunch = false
	}

	func disableAutoReconnect() {
		endSession()
		lastPeerId = nil
		lastHostname = nil
	}
}
