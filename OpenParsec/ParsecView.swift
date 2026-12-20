import SwiftUI
import ParsecSDK
import Foundation
import AVFoundation
import Combine

struct ParsecStatusBar: View {
	@Binding var showMenu: Bool
	@State var metricInfo: String = "Loading..."
	@State var renderInfo = ""
	@Binding var showDCAlert: Bool
	@Binding var DCAlertText: String
	@Binding var isReconnecting: Bool
	@Binding var connectionLost: Bool
	@Binding var waitingForNetwork: Bool
	@Binding var waitingForStream: Bool
	@State var networkFailureSince: Date?
	@State var frameHeld = false
	@State var parsecViewController: ParsecViewController?
	@State var wasDisconnected: Bool = true
	@State var liveSince: CFTimeInterval?
	@State var seenInterfaceChanges = NetworkWatcher.shared.interfaceChanges
	let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
	let onSilentDisconnect: () -> Void

	init(showMenu: Binding<Bool>, showDCAlert: Binding<Bool>, DCAlertText: Binding<String>, parsecViewController: ParsecViewController, isReconnecting: Binding<Bool>, connectionLost: Binding<Bool>, waitingForNetwork: Binding<Bool>, waitingForStream: Binding<Bool>, onSilentDisconnect: @escaping () -> Void) {
		_showMenu = showMenu
		_showDCAlert = showDCAlert
		_DCAlertText = DCAlertText
		_isReconnecting = isReconnecting
		_connectionLost = connectionLost
		_waitingForNetwork = waitingForNetwork
		_waitingForStream = waitingForStream
		self.parsecViewController = parsecViewController
		self.onSilentDisconnect = onSilentDisconnect
	}

	var body: some View {
		// Overlay elements
		if showMenu || SettingsHandler.alwaysShowStatus {
			VStack {
				Text(metricInfo)
					.frame(minWidth: 200, maxWidth: .infinity, maxHeight: 20)
					.multilineTextAlignment(.leading)
					.font(.system(size: 10))
					.lineSpacing(20)
					.lineLimit(nil)
				if !renderInfo.isEmpty {
					Text(renderInfo)
						.frame(minWidth: 200, maxWidth: .infinity, maxHeight: 20)
						.font(.system(size: 10))
				}
				if let controller = parsecViewController {
					ResolutionMismatchStats(status: controller.resolutionStatus)
				}
			}
			.background(Rectangle().fill(Color("BackgroundPrompt").opacity(0.75)))
			.foregroundColor(Color("Foreground"))
			.frame(maxHeight: .infinity, alignment: .top)
			.zIndex(1)

		}
		EmptyView()
			.onReceive(timer) { _ in
				poll()
			}
	}

	var deviceState: String {
		var state = ProcessInfo.processInfo.isLowPowerModeEnabled ? "    Low Power" : ""
		switch ProcessInfo.processInfo.thermalState {
		case .fair: state += "    Warm"
		case .serious: state += "    Hot"
		case .critical: state += "    Very Hot"
		default: break
		}
		return state
	}

	func holdFrame(_ hold: Bool) {
		var pumping = false
		if #available(iOS 15.0, *) { pumping = PictureInPictureManager.shared.isPumping }
		if hold {
			frameHeld = true
			if !pumping { ParsecBackgroundManager.shared.glkViewController?.isPaused = true }
		} else if frameHeld {
			frameHeld = false
			if !pumping { ParsecBackgroundManager.shared.glkViewController?.isPaused = false }
		}
	}

	func pictureBack() {
		guard isReconnecting, liveSince != nil else { return }
		ParsecBackgroundManager.shared.onNextFrame = nil
		liveSince = nil
		withAnimation(.easeOut(duration: 0.3)) {
			isReconnecting = false
			waitingForStream = false
		}
		appNote("[reconnect] picture back")
	}

	func poll() {
		guard UIApplication.shared.applicationState != .inactive else { return }
		if showDCAlert || ParsecBackgroundManager.shared.isPaused || ParsecBackgroundManager.shared.endedByUser {
			return
		}

		var pcs = ParsecClientStatus()
		var status = CParsec.getStatusEx(&pcs)
		if status == PARSEC_OK, pcs.decoder.0.width > 0, pcs.decoder.0.height > 0,
		   let state = parsecViewController?.resolutionStatus {
			let decoded = CGSize(width: Int(pcs.decoder.0.width), height: Int(pcs.decoder.0.height))
			if state.reported != decoded { state.reported = decoded }
		}

		var pipActive = false
		if #available(iOS 15.0, *) {
			pipActive = PictureInPictureManager.shared.isPiPActive
		}
		let offline = NetworkWatcher.shared.noNetwork

		if waitingForNetwork {
			if offline {
				holdFrame(true)
				return
			}
			waitingForNetwork = false
			ParsecBackgroundManager.shared.resumedAt = Date()
			if let peerId = ParsecBackgroundManager.shared.lastPeerId {
				let mgr = ParsecBackgroundManager.shared
				mgr.reconnectAttempts = 1
				appNote("[reconnect] network back, reconnecting")
				isReconnecting = true
				parsecViewController?.resetKeyState()
				CParsec.reconnect(peerId)
				mgr.reconnectStartTime = Date()
				return
			}
		}

		if status == PARSEC_OK && !isReconnecting && !pipActive {
			if offline {
				appNote("[stream] no network, not waiting on sdk")
				status = NETWORK_ERR_INTERRUPTED
			} else if SettingsHandler.autoReconnect && NetworkWatcher.shared.interfaceChanges != seenInterfaceChanges {
				appNote("[stream] network interface changed, reconnecting")
				status = NETWORK_ERR_INTERRUPTED
			}
		}
		seenInterfaceChanges = NetworkWatcher.shared.interfaceChanges

		if status == PARSEC_OK && pcs.networkFailure && !isReconnecting && !pipActive {
			if networkFailureSince == nil { networkFailureSince = Date() }
			let lost = Date().timeIntervalSince(networkFailureSince!)
			let justResumed = Date().timeIntervalSince(ParsecBackgroundManager.shared.resumedAt ?? .distantPast) < 10
			connectionLost = true
			if lost >= 3 || justResumed {
				networkFailureSince = nil
				connectionLost = false
				ParsecBackgroundManager.shared.resumedAt = nil
				status = NETWORK_ERR_INTERRUPTED
				appNote("[stream] network failure held, treating it as a lost connection")
			}
		} else {
			networkFailureSince = nil
			connectionLost = false
		}

		if status != PARSEC_OK {
			liveSince = nil
			waitingForStream = false
			ParsecBackgroundManager.shared.onNextFrame = nil
			holdFrame(true)
			if ParsecBackgroundManager.shared.isMarkedForReconnect {
				return
			}

			if offline && !pipActive {
				isReconnecting = false
				connectionLost = false
				if SettingsHandler.autoReconnect && ParsecBackgroundManager.shared.lastPeerId != nil {
					ParsecBackgroundManager.shared.reconnectAttempts = 0
					waitingForNetwork = true
					appNote("[stream] no network, waiting")
					return
				}
				appNote("[stream] ended, no network, alert")
				DCAlertText = "No network connection"
				showDCAlert = true
				return
			}

			let setupFailure = isReconnecting ? CParsec.setupError.flatMap { $0.at > ParsecBackgroundManager.shared.reconnectStartTime ? $0.line : nil } : nil

			if status == PARSEC_CONNECTING && isReconnecting && setupFailure == nil {
				if Date().timeIntervalSince(ParsecBackgroundManager.shared.reconnectStartTime) < 15 {
					return
				}
			}

			if status == CONNECT_WRN_APPROVAL && isReconnecting && setupFailure == nil {
				if Date().timeIntervalSince(ParsecBackgroundManager.shared.reconnectStartTime) < 60 {
					return
				}
			}

			// PiP: connection died (screen lock killed GPU). Kill connection+audio once,
			// subsequent polls exit via isMarkedForReconnect above.
			if pipActive {
				appNote("[stream] lost during picture in picture, status \(status.rawValue), reconnect owed")
				CParsec.disconnect()
				try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
				ParsecBackgroundManager.shared.connectionDidEnd()
				ParsecBackgroundManager.shared.markForReconnect()
				wasDisconnected = true
				return
			}

			let retrySetupOnce = setupFailure != nil && ParsecBackgroundManager.shared.reconnectAttempts == 0
			if SettingsHandler.autoReconnect || retrySetupOnce, !status.isPermanentFailure || (status == CONNECT_WRN_APPROVAL && setupFailure != nil), let peerId = ParsecBackgroundManager.shared.lastPeerId {
				let mgr = ParsecBackgroundManager.shared
				if mgr.reconnectAttempts < 3 {
					let gap: TimeInterval = mgr.reconnectAttempts == 0 ? 0 : mgr.reconnectAttempts == 1 ? 2 : 5
					if Date().timeIntervalSince(mgr.reconnectStartTime) < gap {
						return
					}
					mgr.reconnectAttempts += 1
					appNote("[reconnect] attempt \(mgr.reconnectAttempts) after status \(status.rawValue)\(setupFailure.map { ", sdk setup failed: \($0)" } ?? "")")
					isReconnecting = true
					parsecViewController?.resetKeyState()
					CParsec.reconnect(peerId)
					mgr.reconnectStartTime = Date()
					return
				}
				mgr.reconnectAttempts = 0
			}

			isReconnecting = false
			wasDisconnected = true
			let silent = SettingsHandler.autoReconnect && !SettingsHandler.errorPrompts && !status.isPermanentFailure
			appNote("[stream] ended, status \(status.rawValue), \(silent ? "silent" : "alert")")
			if silent {
				// silent: auto-reconnect spent its retries, dont nag with an alert
				onSilentDisconnect()
			} else {
				DCAlertText = status.connectionMessage()
				showDCAlert = true
			}
			return
		}

		holdFrame(connectionLost)

		if isReconnecting {
			if liveSince == nil {
				liveSince = CACurrentMediaTime()
				withAnimation(.easeInOut(duration: 0.2)) { waitingForStream = true }
				ParsecBackgroundManager.shared.onNextFrame = { pictureBack() }
				ParsecBackgroundManager.shared.reconnectAttempts = 0
				appNote("[reconnect] live again")
				ParsecView.getHostUserData()
				// SDK forgets stream dims on reconnect, re-send them so the frame fills not corners
				if let vc = parsecViewController {
					let viewport = vc.streamViewportFrame(in: vc.view.bounds)
					if StreamViewport.pixelSize(viewport.size, scale: vc.displayScale) != nil {
						CParsec.setFrame(viewport.width, viewport.height, vc.displayScale)
					}
				}
			}
			if CParsec.runningRenderer != .metal || CACurrentMediaTime() - liveSince! > 6 {
				pictureBack()
			}
		}

		if showMenu || SettingsHandler.alwaysShowStatus {
			let str = String.fromBuffer(&pcs.decoder.0.name.0, length: 16).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
			metricInfo = "Decode \(String(format: "%.2f", pcs.`self`.metrics.0.decodeLatency))ms    Encode \(String(format: "%.2f", pcs.`self`.metrics.0.encodeLatency))ms    Network \(String(format: "%.2f", pcs.`self`.metrics.0.networkLatency))ms \(NetworkWatcher.shared.interfaceDescription.capitalized)\(deviceState)    Bitrate \(String(format: "%.2f", pcs.`self`.metrics.0.bitrate))Mbps    Queue \(pcs.`self`.metrics.0.queuedFrames)    Draw \(String(format: "%.0f", CParsec.drawRate))fps \(CParsec.rendererName)    \(DataManager.model.encoderFPS > 0 ? "Host \(DataManager.model.encoderFPS)fps    " : "")\(pcs.decoder.0.h265 ? "H265" : "H264") \(pcs.decoder.0.width)x\(pcs.decoder.0.height) \(pcs.decoder.0.color444 ? "4:4:4" : "4:2:0") \(str)"
			renderInfo = SettingsHandler.showRenderStats && CParsec.runningRenderer == .metal ? CParsec.renderStats : ""
		}
	}


}

struct ResolutionCountdownProgress: View {
	@ObservedObject var status: ResolutionStatus
	let width: CGFloat

	var body: some View {
		if let countdown = status.countdown {
			TimelineView(.periodic(from: Date(), by: 0.1)) { _ in
				let duration = max(0.001, countdown.end - countdown.start)
				let remaining = max(0, min(duration, countdown.end - ProcessInfo.processInfo.systemUptime))
				ProgressView(value: remaining, total: duration)
					.progressViewStyle(.linear)
					.frame(width: width)
					.accessibilityLabel("Resolution change")
					.accessibilityValue("\(Int(ceil(remaining))) seconds remaining")
			}
			.allowsHitTesting(false)
		}
	}
}

struct ResolutionStatusToolbar: View {
	@ObservedObject var status: ResolutionStatus
	let visible: Bool

	var body: some View {
		if visible && status.countdown != nil {
			NavigationView {
				Color.clear
					.background(ResolutionToolbarBackground())
					.navigationBarHidden(true)
					.toolbar {
						ToolbarItem(placement: .status) {
							ResolutionCountdownProgress(status: status, width: 120)
						}
					}
			}
			.navigationViewStyle(.stack)
			.allowsHitTesting(false)
		}
	}
}

private struct ResolutionToolbarBackground: UIViewControllerRepresentable {
	func makeUIViewController(context: Context) -> Controller { Controller() }
	func updateUIViewController(_ controller: Controller, context: Context) {}

	final class Controller: UIViewController {
		override func loadView() {
			view = UIView()
			view.backgroundColor = .clear
			view.isUserInteractionEnabled = false
		}

		override func viewWillLayoutSubviews() {
			super.viewWillLayoutSubviews()
			guard let navigation = navigationController else { return }
			navigation.view.backgroundColor = .clear
			var ancestor = parent
			while let controller = ancestor, controller !== navigation {
				controller.view.backgroundColor = .clear
				ancestor = controller.parent
			}
		}
	}
}

struct ResolutionMismatchStats: View {
	@ObservedObject var status: ResolutionStatus
	@ObservedObject private var settings = SettingsStore.shared

	var body: some View {
		if settings.showRenderStats,
		   let requested = status.requested, let reported = status.reported,
		   requested != reported {
			Text("Requested \(size(requested)), host \(size(reported))")
				.font(.system(size: 10))
				.foregroundColor(Color("Foreground"))
				.multilineTextAlignment(.center)
				.frame(maxWidth: .infinity)
				.background(Color("BackgroundPrompt").opacity(0.75))
				.allowsHitTesting(false)
		}
	}

	private func size(_ value: CGSize) -> String {
		String(format: "%.0fx%.0f", value.width, value.height)
	}
}

// CRITICAL: This class exists to PERSIST the ParsecViewController instance across SwiftUI view updates.
// Do not remove or change to a struct. If ParsecViewController is recreated, the keyboard responder chain breaks.
class ParsecSession: ObservableObject {
    let controller: ParsecViewController

    init() {
        self.controller = ParsecViewController()
    }
}

struct MenuRowsHeightKey: PreferenceKey {
	static let defaultValue: CGFloat = 0

	static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
		value = max(value, nextValue())
	}
}

struct ParsecView: View {
	@ObservedObject private var workspace = DesktopWorkspace.shared
	@State private var addingDesktop = false
	var controller: ContentView?

	@State var showDCAlert: Bool = false
	@State var DCAlertText: String = "Disconnected (reason unknown)"
	@State var metricInfo: String = "Loading..."

	@State var hideOverlay: Bool = false
	@State var hideKeyboardButton: Bool = false
	@State var koreanKeyboard: Bool = false
	@AppStorage("keyboardHintShown") var keyboardHintShown: Bool = false
	@AppStorage("keyboardPanHintShown") var keyboardPanHintShown: Bool = false
	@State var hint: String?
	@State var showMenu: Bool = false
	@State var menuRowsHeight: CGFloat = 0
	@ScaledMetric var menuWidth: CGFloat = 230
	@AppStorage("menuSwipeHintShown") var menuSwipeHintShown: Bool = false

	@State var showKeyboard: Bool = false
	@State var zoomEnabled: Bool = false
	@Environment(\.verticalSizeClass) var verticalSizeClass
	@State private var overlayViewport: CGRect = .zero
	@State private var overlayBounds: CGRect = .zero
	@State private var overlaySafeArea: UIEdgeInsets = .zero

	@State var muted: Bool = false
	@State var preferH265: Bool = true
	@State var isReconnecting: Bool = false
	@State var connectionLost: Bool = false
	@State var showSettings: Bool = false
	@State var decoderAtOpen: DecoderPref = .h264
	@State var fpsAtOpen: Int = 0
	@State var pipAtOpen: Bool = false
	@State var resolutionAtOpen: ParsecResolution = .client
	@State var bitrateAtOpen: Int = 0
	@State var waitingForNetwork: Bool = false
	@State var waitingForStream: Bool = false

	@State var resolutions: [ParsecResolution]
	@State var bitrates: [Int]

    // Persist the VC across view updates using StateObject.
    // CRITICAL: Changing this to @State or a simple var will break the keyboard after menu interactions.
	@StateObject var session = ParsecSession()

    // Observer shared state for updates
    @ObservedObject var dataModel = DataManager.model
	@ObservedObject var settingsStore = SettingsStore.shared

    // Computed property for convenience refactoring
    var parsecViewController: ParsecViewController {
        return session.controller
    }

	// @State var showDisplays: Bool = false

	init(_ controller: ContentView?) {
		self.controller = controller

		_muted = State(initialValue: SettingsHandler.startMuted)
		_zoomEnabled = State(initialValue: SettingsHandler.zoomEnabled)
		_resolutions = State(initialValue: ParsecResolution.resolutions)
		_bitrates = State(initialValue: ParsecResolution.bitrates)

    }

    // We need to set up the callback somewhere safer than init.
    // 'onAppear' is a good place, or inside the init of ParsecSession if possible (but it doesn't have access to binding).
    // Let's use onAppear/post.

	var body: some View {
		ZStack {

			UIViewControllerWrapper(self.parsecViewController)
				.edgesIgnoringSafeArea(.all)
				.zIndex(1)
				.prefersPersistentSystemOverlaysHidden()

			ParsecStatusBar(showMenu: $showMenu, showDCAlert: $showDCAlert, DCAlertText: $DCAlertText, parsecViewController: parsecViewController, isReconnecting: $isReconnecting, connectionLost: $connectionLost, waitingForNetwork: $waitingForNetwork, waitingForStream: $waitingForStream, onSilentDisconnect: { disconnect() })
				.padding(streamOverlayInsets)

			if isReconnecting || connectionLost || waitingForNetwork {
				VStack(spacing: 12) {
					VStack(spacing: 12) {
						if waitingForNetwork {
							Image(systemName: "wifi.slash")
								.font(.system(size: 34, weight: .medium))
								.foregroundColor(.white)
						} else {
							ActivityIndicator(isAnimating: .constant(true), style: .large, tint: .white)
						}
						Text(overlayTitle)
							.font(.system(size: 16, weight: .medium))
							.foregroundColor(.white)
							.id(waitingForStream)
							.transition(.opacity)
						if waitingForNetwork {
							Text("OpenParsec will reconnect when you're back online")
								.font(.system(size: 13))
								.foregroundColor(.white)
								.opacity(0.7)
						}
						Button(action: { disconnect() }) {
							Text("Close")
								.font(.system(size: 15, weight: .semibold))
								.foregroundColor(.white)
								.padding(.horizontal, 20)
								.frame(minHeight: 44)
								.background(Color.white.opacity(0.2))
								.cornerRadius(8)
						}
						.padding(.top, 4)
					}
					.padding(.horizontal, 24)
					.padding(.vertical, 20)
					.background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.75)))
					if settingsStore.showConnectionLog {
						ConnectionLogPanel()
					}
				}
				.frame(maxWidth: .infinity, maxHeight: .infinity)
				.padding(streamOverlayInsets)
				.background(Color.black.opacity(0.6))
				.transition(.asymmetric(insertion: .identity, removal: .opacity))
				.zIndex(10)
			}

			if dataModel.isBlocked {
				Text("Host is using the machine")
					.foregroundColor(.white)
					.padding(.horizontal, 16)
					.padding(.vertical, 10)
					.background(Color("BackgroundPrompt").opacity(0.85))
					.cornerRadius(8)
					.frame(maxWidth: .infinity, maxHeight: .infinity)
					.padding(streamOverlayInsets)
					.allowsHitTesting(false)
					.zIndex(3)
			}

			if let hint = hint {
				Text(hint)
					.multilineTextAlignment(.center)
					.foregroundColor(.white)
					.padding(.horizontal, 16)
					.padding(.vertical, 10)
					.background(Color("BackgroundPrompt").opacity(0.85))
					.cornerRadius(8)
					.padding(.top, showKeyboard ? 100 : 0)
					.frame(maxHeight: .infinity, alignment: showKeyboard ? .top : .center)
					.padding(streamOverlayInsets)
					.allowsHitTesting(false)
					.zIndex(3)
			}

			HStack(alignment: .top, spacing: 0) {
				VStack {
					if !hideOverlay {
						HStack {
							Button(action: {
								if showMenu {
									showMenu = false
								} else {
									showMenu = true
									ParsecView.getHostUserData()
								}
							}) {
								Image("IconTransparent")
									.resizable()
									.aspectRatio(contentMode: .fit)
									.frame(width: 48, height: 48)
									.background(Rectangle().fill(Color("BackgroundPrompt").opacity(showMenu ? 0.75 : 1)))
									.cornerRadius(8)
									.opacity(showMenu ? 1 : 0.25)
							}
							.padding()
							if !showMenu {
								ResolutionCountdownProgress(status: parsecViewController.resolutionStatus, width: 44)
							}
							Spacer()
						}
					}
					if !hideKeyboardButton {
						HStack {
							Button(action: toggleKeyboard) {
								Image(systemName: "keyboard")
									.resizable()
									.aspectRatio(contentMode: .fit)
									.frame(width: 32, height: 32)
									.foregroundColor(Color("Foreground"))
									.padding(8)
									.background(Rectangle().fill(Color("BackgroundPrompt").opacity(showKeyboard ? 0.75 : 0.5)))
									.cornerRadius(8)
							}
							.padding(.leading)
							Spacer()
						}
					}
					if koreanKeyboard && !hideOverlay {
						HStack {
							Button(action: { parsecViewController.toggleKoreanInput() }) {
								Text("한/영")
									.font(.system(size: 16, weight: .semibold))
									.foregroundColor(Color("Foreground"))
									.padding(10)
									.background(Rectangle().fill(Color("BackgroundPrompt").opacity(0.5)))
									.cornerRadius(8)
							}
							.accessibilityLabel("Toggle Korean input on Windows")
							.padding(.leading)
							Spacer()
						}
					}
					if showMenu && !usesHorizontalMenu {
						HStack {
							menuPanel
							Spacer()
						}
						.layoutPriority(1)
					}
					Spacer()
				}
				.fixedSize(horizontal: showMenu && usesHorizontalMenu, vertical: false)
				if showMenu && usesHorizontalMenu {
					menuPanel
						.padding(.top)
					Spacer()
				}
			}
			.padding(streamOverlayInsets)
			.overlay {
				ResolutionStatusToolbar(status: parsecViewController.resolutionStatus, visible: showMenu && !hideOverlay)
					.padding(streamOverlayInsets)
			}
			.zIndex(2)
		}
		.ignoresSafeArea(.keyboard)
		.statusBarHidden(SettingsHandler.hideStatusBar)
		.alert(isPresented: $showDCAlert) {
			Alert(title: Text(DCAlertText),
				  message: DCAlertText == "No network connection" ? Text("Reconnect once you're back online") : nil,
				  primaryButton: .default(Text("Reconnect"), action: {
					guard let peerId = ParsecBackgroundManager.shared.lastPeerId else {
						disconnect()
						return
					}
					if NetworkWatcher.shared.noNetwork {
						DispatchQueue.main.async {
							DCAlertText = "No network connection"
							showDCAlert = true
						}
						return
					}
					showDCAlert = false
					reconnectTo(peerId)
				  }),
				  secondaryButton: .cancel(Text("Close"), action: {disconnect()}))
		}
		.onChange(of: showSettings) { open in
			parsecViewController.keysPaused = open
			if !open { applyStreamSettings() }
		}
		.onChange(of: isReconnecting) { reconnecting in
			if !reconnecting {
				CParsec.setMuted(muted)
				if muted { CParsec.pause(video: false, audio: true) }
			}
		}
		.onAppear {
			workspace.primaryController = parsecViewController
			post()
			parsecViewController.setWorkspaceFocus(workspace.focus == nil)
		}
		.onChange(of: workspace.focus) { focus in
			parsecViewController.setWorkspaceFocus(focus == nil && !addingDesktop)
		}
		.sheet(isPresented: $addingDesktop, onDismiss: {
			parsecViewController.setWorkspaceFocus(workspace.focus == nil)
		}) { DesktopChooser() }
		.onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ParsecBackgroundDisconnect"))) { _ in
			if #available(iOS 15.0, *) {
				if PictureInPictureManager.shared.isPiPActive {
					return
				}
			}
			disconnect(isBackgroundDisconnect: true)
		}
		.overlay(SettingsView(visible: $showSettings))

	}

	private var usesHorizontalMenu: Bool {
		verticalSizeClass == .compact || (!overlayViewport.isEmpty && overlayViewport.height < 400 && overlayViewport.width > overlayViewport.height)
	}

	private var streamOverlayInsets: EdgeInsets {
		guard !overlayViewport.isEmpty, !overlayBounds.isEmpty else { return EdgeInsets() }
		return EdgeInsets(
			top: max(0, overlayViewport.minY - overlaySafeArea.top),
			leading: max(0, overlayViewport.minX - overlaySafeArea.left),
			bottom: max(0, overlayBounds.maxY - overlayViewport.maxY - overlaySafeArea.bottom),
			trailing: max(0, overlayBounds.maxX - overlayViewport.maxX - overlaySafeArea.right)
		)
	}

	var menuPanel: some View {
		VStack(spacing: 3) {
			ScrollView {
				VStack(spacing: 3) {
					Button {
						showMenu = false
						parsecViewController.setWorkspaceFocus(false)
						addingDesktop = true
					} label: {
						Label("Add Desktop", systemImage: "plus.rectangle.on.rectangle")
							.frame(maxWidth: .infinity, minHeight: 44)
					}
					Button(action: disableOverlay) {
						Text("Hide Buttons")
							.padding(8)
							.frame(maxWidth: .infinity)
							.multilineTextAlignment(.center)
					}
					Button(action: toggleMute) {
						Text("Sound: \(muted ? "OFF" : "ON")")
							.padding(8)
							.frame(maxWidth: .infinity)
							.multilineTextAlignment(.center)
					}
					Menu {
						ForEach(resolutions, id: \.self) { resolution in
							Button(action: {
								changeResolution(res: resolution)
							}) {
								if resolution.width == dataModel.resolutionX && resolution.height == dataModel.resolutionY {
									Label(resolution.desc, systemImage: "checkmark")
								} else {
									Text(resolution.desc)
								}
							}
						}
					} label: {
						Text("Resolution")
							.padding(8)
							.frame(maxWidth: .infinity)
							.multilineTextAlignment(.center)
					}
					Menu {
						Button(action: {
							changeBitRate(bitrate: 0)
						}) {
							if settingsStore.bitrate == 0 {
								Label("Host Default", systemImage: "checkmark")
							} else {
								Text("Host Default")
							}
						}
						ForEach(bitrates, id: \.self) { bitrate in
							Button(action: {
								changeBitRate(bitrate: bitrate)
							}) {
								if bitrate == settingsStore.bitrate {
									Label("\(bitrate) Mbps", systemImage: "checkmark")
								} else {
									Text("\(bitrate) Mbps")
								}
							}
						}
					} label: {
						Text("Bitrate")
							.padding(8)
							.frame(maxWidth: .infinity)
							.multilineTextAlignment(.center)
					}
					if DataManager.model.displayConfigs.count > 1 {
						Menu {
							Button("Auto") {
								changeDisplay(displayId: "none")
							}
							ForEach(DataManager.model.displayConfigs, id: \.self) { config in
								Button("\(config.name) \(config.adapterName)") {
									changeDisplay(displayId: config.id)
								}
							}
						} label: {
							Text("Switch Display")
								.padding(8)
								.frame(maxWidth: .infinity)
								.multilineTextAlignment(.center)
						}
					}

					Button(action: toggleConstantFps) {
						Text("Constant Frame Rate: \(dataModel.constantFps ? "ON" : "OFF")")
							.padding(8)
							.frame(maxWidth: .infinity)
							.multilineTextAlignment(.center)
					}
					if parsecViewController.adaptive {
						Button {
							parsecViewController.setFullscreen(!parsecViewController.fullscreen)
							showMenu = false
						} label: {
							Label("Fullscreen", systemImage: parsecViewController.fullscreen ? "checkmark.square" : "square")
								.frame(maxWidth: .infinity, minHeight: 44)
						}
						.accessibilityValue(parsecViewController.fullscreen ? "On" : "Off")
					} else {
						Button {
							parsecViewController.setDesktopFill((parsecViewController.scrollView?.zoomScale ?? 1) <= 1.01)
							showMenu = false
						} label: {
							Label((parsecViewController.scrollView?.zoomScale ?? 1) > 1.01 ? "Fit Desktop" : "Fill Display",
								systemImage: "arrow.up.left.and.arrow.down.right")
								.frame(maxWidth: .infinity, minHeight: 44)
						}
						Button(action: toggleZoom) {
							Text("Pinch to Zoom: \(zoomEnabled ? "ON" : "OFF")")
								.padding(8)
								.frame(maxWidth: .infinity)
								.multilineTextAlignment(.center)
						}
					}
					Button(action: toggleTouchMode) {
						Text("Touch Mode: \(settingsStore.cursorMode == .direct ? "Direct" : "Touchpad")")
							.padding(8)
							.frame(maxWidth: .infinity)
							.multilineTextAlignment(.center)
					}
					Button(action: openSettings) {
						Text("Settings")
							.padding(8)
							.frame(maxWidth: .infinity)
							.multilineTextAlignment(.center)
					}
				}
				.background(GeometryReader { proxy in
					Color.clear.preference(key: MenuRowsHeightKey.self, value: proxy.size.height)
				})
			}
			.frame(maxHeight: menuRowsHeight)
			.onPreferenceChange(MenuRowsHeightKey.self) { menuRowsHeight = $0 }
			Rectangle()
				.fill(Color("Foreground"))
				.opacity(0.25)
				.frame(height: 1)
			Button(action: { disconnect()}) {
				Text("Disconnect")
					.fontWeight(.semibold)
					.foregroundColor(.red)
					.padding(8)
					.frame(maxWidth: .infinity)
					.multilineTextAlignment(.center)
			}
		}
		.background(Rectangle().fill(Color("BackgroundPrompt")))
		.foregroundColor(Color("Foreground"))
		.frame(maxWidth: min(menuWidth, max(1, (overlayViewport.isEmpty ? parsecViewController.view.bounds.width : overlayViewport.width) - 32)))
		.cornerRadius(8)
		.padding(.horizontal)
		// .edgesIgnoringSafeArea(.all)
	}

	var overlayTitle: String {
		if waitingForNetwork {
			return "No network connection"
		}
		if !isReconnecting {
			return "Connection lost..."
		}
		if waitingForStream {
			return "Reconnected, waiting for the stream..."
		}
		return ParsecBackgroundManager.shared.lastHostname.map { "Reconnecting to \($0)..." } ?? "Reconnecting..."
	}

	func post() {
		ParsecBackgroundManager.shared.onShouldDisconnect = {
			NotificationCenter.default.post(name: NSNotification.Name("ParsecBackgroundDisconnect"), object: nil)
		}
		ParsecBackgroundManager.shared.onEndedInBackground = { [self] in
			ParsecBackgroundManager.shared.onNextFrame = nil
			waitingForStream = false
			if showDCAlert || waitingForNetwork { return }
			isReconnecting = true
		}
		ParsecBackgroundManager.shared.onResumeEndedSession = { [self] in
			if showDCAlert || waitingForNetwork { return }
			guard let peerId = ParsecBackgroundManager.shared.lastPeerId else { return }
			appNote("[reconnect] back from the background, reconnecting")
			reconnectTo(peerId)
			ParsecBackgroundManager.shared.reconnectAttempts = 1
		}
		if #available(iOS 15.0, *) {
			PictureInPictureManager.shared.onPiPStopped = { [self] in
				if UIApplication.shared.applicationState != .active {
					ParsecBackgroundManager.shared.glkViewController?.isPaused = true
					CParsec.sendReleaseMessage()
					CParsec.pause()
					ParsecBackgroundManager.shared.isPaused = true
					if UIApplication.shared.applicationState == .background {
						ParsecBackgroundManager.shared.holdSessionInBackground()
					}
				} else {
					if ParsecBackgroundManager.shared.isReconnecting {
						return
					}
					// Check actual Parsec status — timers don't reliably fire in background
					var pcs = ParsecClientStatus()
					let currentStatus = CParsec.getStatusEx(&pcs)
					if currentStatus != PARSEC_OK || ParsecBackgroundManager.shared.isMarkedForReconnect {
						CParsec.disconnect()
						try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
						ParsecBackgroundManager.shared.markForReconnect()
						DispatchQueue.main.async {
							self.disconnect(isBackgroundDisconnect: true)
						}
					}
				}
			}
			PictureInPictureManager.shared.onPiPStartFailed = {
				if UIApplication.shared.applicationState != .active {
					ParsecBackgroundManager.shared.glkViewController?.isPaused = true
					CParsec.sendReleaseMessage()
					CParsec.pause()
					ParsecBackgroundManager.shared.isPaused = true
					if UIApplication.shared.applicationState == .background {
						ParsecBackgroundManager.shared.holdSessionInBackground()
					}
				}
			}
		}

		CParsec.applyConfig()
		CParsec.setMuted(muted)
		if muted { CParsec.pause(video: false, audio: true) }
		parsecViewController.setZoomEnabled(zoomEnabled)

		DataManager.model.constantFps = SettingsHandler.constantFps

		let viewport = parsecViewController.streamViewportFrame(in: parsecViewController.view.bounds)
		if let pixels = parsecViewController.clientPixels(for: viewport.size, scale: parsecViewController.displayScale) {
			ParsecResolution.updateClientResolution(width: Int(pixels.width), height: Int(pixels.height))
		}
		let viewportBinding = $overlayViewport
		let boundsBinding = $overlayBounds
		let safeAreaBinding = $overlaySafeArea
		let streamController = parsecViewController
		parsecViewController.onStreamViewportChanged = { [weak streamController] frame in
			guard let streamController = streamController else { return }
			let bounds = streamController.view.bounds
			let safeArea = streamController.view.safeAreaInsets
			DispatchQueue.main.async {
				viewportBinding.wrappedValue = frame
				boundsBinding.wrappedValue = bounds
				safeAreaBinding.wrappedValue = safeArea
			}
		}
		overlayViewport = viewport
		overlayBounds = parsecViewController.view.bounds
		overlaySafeArea = parsecViewController.view.safeAreaInsets

		ParsecView.getHostUserData()

		hideOverlay = SettingsHandler.noOverlay
		hideKeyboardButton = !SettingsHandler.showKeyboardButton
		koreanKeyboard = SettingsHandler.koreanKeyboard
		parsecViewController.updateMenuEdgeSwipe(menuHidden: hideOverlay)
		offerHint()

		let overlayHidden = $hideOverlay
		let keyboardButtonHidden = $hideKeyboardButton
		let menuShown = $showMenu
		parsecViewController.onMenuEdgeSwipe = {
			overlayHidden.wrappedValue = false
			keyboardButtonHidden.wrappedValue = !SettingsHandler.showKeyboardButton
			menuShown.wrappedValue = true
			ParsecView.getHostUserData()
		}

        let keyboardShown = $showKeyboard
        parsecViewController.onKeyboardVisibilityChanged = { visible in
            keyboardShown.wrappedValue = visible
        }
		let hint = $hint
		let panHintShown = $keyboardPanHintShown
		parsecViewController.onKeyboardCoversPicture = {
			guard !panHintShown.wrappedValue else { return }
			panHintShown.wrappedValue = true
			withAnimation { hint.wrappedValue = "Part of the screen is under the keyboard\nDrag ↕\u{FE0E} to move it into view" }
			DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
				withAnimation { hint.wrappedValue = nil }
			}
		}

		parsecViewController.onPointerNotCaptured = {
			withAnimation { hint.wrappedValue = "The mouse is not captured\nUse the app full screen, with no app in Slide Over" }
			DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
				withAnimation { hint.wrappedValue = nil }
			}
		}

		showKeyboard = parsecViewController.keyboardVisible
	}

	func openSettings() {
		decoderAtOpen = SettingsHandler.decoder
		fpsAtOpen = SettingsHandler.preferredFramesPerSecond
		pipAtOpen = SettingsHandler.enablePiP
		resolutionAtOpen = SettingsHandler.resolution
		bitrateAtOpen = SettingsHandler.bitrate
		showMenu = false
		if showKeyboard { toggleKeyboard() }
		withAnimation(.easeInOut(duration: 0.24)) { showSettings = true }
	}

	func applyStreamSettings() {
		zoomEnabled = SettingsHandler.zoomEnabled
		parsecViewController.setZoomEnabled(zoomEnabled)
		parsecViewController.updatePanHandle()
		parsecViewController.positionCursorOverlay()
		hideOverlay = SettingsHandler.noOverlay
		hideKeyboardButton = !SettingsHandler.showKeyboardButton
		koreanKeyboard = SettingsHandler.koreanKeyboard
		parsecViewController.applyKoreanKeyboardSetting()
		parsecViewController.updateMenuEdgeSwipe(menuHidden: hideOverlay)
		offerHint()
		if SettingsHandler.clipboardSync { ClipboardSync.shared.start() } else { ClipboardSync.shared.stop() }

		var hostConfigChanged = false
		if SettingsHandler.resolution != resolutionAtOpen {
			parsecViewController.manualResolution(SettingsHandler.resolution)
			hostConfigChanged = true
		}
		if SettingsHandler.constantFps != DataManager.model.constantFps {
			DataManager.model.constantFps = SettingsHandler.constantFps
			hostConfigChanged = true
		}
		if SettingsHandler.preferredFramesPerSecond != fpsAtOpen {
			hostConfigChanged = true
		}
		if hostConfigChanged { CParsec.updateHostVideoConfig() }
		if SettingsHandler.bitrate != bitrateAtOpen { applyBitrate() }
		if SettingsHandler.preferredFramesPerSecond != fpsAtOpen { parsecViewController.applyFrameRate() }
		if SettingsHandler.enablePiP != pipAtOpen {
			ParsecBackgroundManager.shared.reconnectPending = true
			disconnect()
		} else if SettingsHandler.decoder != decoderAtOpen {
			reconnectToApply()
		}
	}

	func reconnectToApply() {
		guard let peerId = ParsecBackgroundManager.shared.lastPeerId else { return }
		appNote("[reconnect] to apply settings")
		reconnectTo(peerId)
	}

	func reconnectTo(_ peerId: String) {
		isReconnecting = true
		ParsecBackgroundManager.shared.reconnectAttempts = 0
		parsecViewController.resetKeyState()
		CParsec.reconnect(peerId)
		ParsecBackgroundManager.shared.reconnectStartTime = Date()
	}

	func disableOverlay() {
		hideOverlay = true
		hideKeyboardButton = true
		showMenu = false
		parsecViewController.updateMenuEdgeSwipe(menuHidden: true)
		offerHint(always: true)
	}

	func offerHint(always: Bool = false) {
		let menu = hideOverlay && (always || !menuSwipeHintShown)
		let keyboard = hideKeyboardButton && (always || !keyboardHintShown)
		guard menu || keyboard else { return }
		if menu { menuSwipeHintShown = true }
		if keyboard { keyboardHintShown = true }
		let text = [menu ? "Swipe from the left edge for the menu" : nil, keyboard ? "Tap with three fingers to show or hide the keyboard" : nil].compactMap { $0 }.joined(separator: "\n")
		withAnimation { hint = text }
		DispatchQueue.main.asyncAfter(deadline: .now() + (menu && keyboard ? 6 : 4)) {
			withAnimation { hint = nil }
		}
	}

	func toggleMute() {
		muted.toggle()
		CParsec.setMuted(muted)
		if muted {
			CParsec.pause(video: false, audio: true)
		} else {
			CParsec.resume()
		}
	}

		/*func genDisplaySheet() -> ActionSheet
	{
		let len:Int = 16
		var outputs = [ParsecOutput?](repeating:nil, count:len)
		ParsecGetOutputs(&outputs, UInt32(len))
		print("Listing \(outputs.count) displays")

		func getDeviceName(_ output:ParsecOutput) -> String
		{
			return withUnsafePointer(to:output.device)
			{
				$0.withMemoryRebound(to: UInt8.self, capacity:MemoryLayout.size(ofValue:$0))
				{
					String(cString:$0)
				}
			}
		}

		let buttons = outputs.enumerated().map
		{ i, output in
			Alert.Button.default(Text("\(i) - \(getDeviceName(output))"), action:{print("Selected device \(i)")})
		}
		return ActionSheet(title: Text("Select a Display:"), buttons:buttons + [Alert.Button.cancel()])
	}*/

	func disconnect(isBackgroundDisconnect: Bool = false) {
		workspace.primaryID = nil
		appNote("[stream] disconnect\(isBackgroundDisconnect ? " in the background" : "")")
		if !isBackgroundDisconnect {
			ParsecBackgroundManager.shared.endSession()
		}
		ParsecBackgroundManager.shared.onResumeEndedSession = nil
		ParsecBackgroundManager.shared.onEndedInBackground = nil
		ParsecBackgroundManager.shared.onNextFrame = nil
		ParsecBackgroundManager.shared.glkViewController?.isPaused = true

		if #available(iOS 15.0, *) {
			PictureInPictureManager.shared.teardown()
		}

		CParsec.sendReleaseMessage()
		CParsec.disconnect()
		DataManager.model.output = "none"
		self.parsecViewController.glkView.cleanUp()
		DispatchQueue.main.async {
			CParsec.drawRate = 0
			CParsec.renderStats = ""
		}

		parsecViewController.scrollView.zoomScale = 1.0
		parsecViewController.scrollView.contentOffset = .zero

		if let c = controller {
			c.setView(.main)
		}
	}

	func changeResolution(res: ParsecResolution) {
        SettingsHandler.resolution = res
		DispatchQueue.main.async {
			parsecViewController.manualResolution(res)
			CParsec.updateHostVideoConfig()
		}
	}

	func changeBitRate(bitrate: Int) {
		SettingsHandler.bitrate = bitrate
		applyBitrate()
	}

	func applyBitrate() {
		let target = SettingsHandler.bitrate > 0 ? SettingsHandler.bitrate : DataManager.model.hostDefaultBitrate
		guard target > 0, target != DataManager.model.bitrate else { return }
		DataManager.model.bitrate = target
		CParsec.updateHostVideoConfig()
	}

	func toggleConstantFps() {
		DispatchQueue.main.async {
			DataManager.model.constantFps.toggle()
			CParsec.updateHostVideoConfig()
			SettingsHandler.constantFps = DataManager.model.constantFps
		}
	}

	func toggleKeyboard() {
		DispatchQueue.main.async {
			showKeyboard.toggle()
			parsecViewController.setKeyboardVisible(showKeyboard)
		}
	}

	func toggleZoom() {
		DispatchQueue.main.async {
			zoomEnabled.toggle()
			parsecViewController.setZoomEnabled(zoomEnabled)
			SettingsHandler.zoomEnabled = zoomEnabled
		}
	}

	func toggleTouchMode() {
		DispatchQueue.main.async {
			SettingsHandler.cursorMode = SettingsHandler.cursorMode == .direct ? .touchpad : .direct
			parsecViewController.updatePanHandle()
		}
	}

	func changeDisplay(displayId: String) {
		DispatchQueue.main.async {
			DataManager.model.output = displayId
			CParsec.updateHostVideoConfig()
		}
	}

	static func getHostUserData() {
		let data = Data()
		CParsec.sendUserData(type: .getVideoConfig, message: data)
		CParsec.sendUserData(type: .getAdapterInfo, message: data)
	}

}

// from https://github.com/utmapp/UTM/blob/117e3a962f2f46f7d847632d65fa7a85a2bb0cfa/Platform/iOS/VMWindowView.swift#L314
private extension View {
	func prefersPersistentSystemOverlaysHidden() -> some View {
		if #available(iOS 16, *) {
			return self.persistentSystemOverlays(.hidden)
		} else {
			return self
		}
	}
}
