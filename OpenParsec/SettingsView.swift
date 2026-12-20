import SwiftUI

struct SettingsView: View {
	@Binding var visible: Bool
	@ObservedObject private var settings = SettingsStore.shared

	let resolutionChoices: [Choice<ParsecResolution>]

	init(visible: Binding<Bool>) {
		_visible = visible
		var tmp: [Choice<ParsecResolution>] = []
		for res in ParsecResolution.resolutions {
			tmp.append(Choice(res.desc, res))
		}
		resolutionChoices = tmp
	}

	var body: some View {
		ZStack {
			if visible {
				// Background
				Rectangle()
					.fill(Color.init(red: 0, green: 0, blue: 0, opacity: 0.67))
					.edgesIgnoringSafeArea(.all)
			}
		}

		ZStack {
			if visible {
				// Main controls
				VStack {
					// Navigation controls
					ZStack {
						Rectangle()
							.fill(Color("BackgroundTab"))
							.frame(height: 52)
							.shadow(color: Color("Shading"), radius: 4, y: 6)
						ZStack {
							HStack {
								Button(action: saveAndExit, label: { Image(systemName: "xmark").scaleEffect(x: -1) })
								 .padding()
								Spacer()
							}
							Text("Settings")
								.multilineTextAlignment(.center)
								.foregroundColor(Color("Foreground"))
								.font(.system(size: 20, weight: .medium))
							Spacer()
						}
						.foregroundColor(Color("AccentColor"))
					}
					.zIndex(1)

					ScrollView {
						VStack {
							CatTitle("Touch & Mouse")
							CatList {
								CatItem("Touch Mode") {
									MultiPicker(selection: $settings.cursorMode, options:
									[
										Choice("Touchpad", CursorMode.touchpad),
										Choice("Direct", CursorMode.direct)
									])
								}
								CatItem("Right Click") {
									MultiPicker(selection: $settings.rightClickPosition, options:
									[
										Choice("First Finger", RightClickPosition.firstFinger),
										Choice("Middle", RightClickPosition.middle),
										Choice("Second Finger", RightClickPosition.secondFinger)
									])
								}
								CatItem("Cursor Momentum") {
									Toggle("", isOn: $settings.cursorMomentum)
										.frame(width: 80)
								}
								CatItem("Tap to Drag") {
									Toggle("", isOn: $settings.tapToDrag)
										.frame(width: 80)
								}
								CatSlider("Pointer Speed", value: $settings.mouseSensitivity, in: 0.1...4, step: 0.1)
								CatSlider("Cursor Size", value: $settings.cursorScale, in: 0.1...4, step: 0.1)
								CatSlider("Scroll Speed", value: $settings.scrollSensitivity, in: 0.5...5, step: 0.5)
								CatItem("Reverse Scrolling") {
									Toggle("", isOn: $settings.reverseScrollDirection)
										.frame(width: 80)
								}
								CatItem("Pinch to Zoom") {
									Toggle("", isOn: $settings.zoomEnabled)
										.frame(width: 80)
								}
							}
							CatTitle("Keyboard")
							CatList {
								CatItem("Show Keyboard Button") {
									Toggle("", isOn: $settings.showKeyboardButton)
										.frame(width: 80)
								}
								CatItem("Option Key as Command") {
									Toggle("", isOn: $settings.optionAsCommand)
										.frame(width: 80)
								}
								CatItem("Windows Korean Keyboard") {
									Toggle("", isOn: $settings.koreanKeyboard)
										.frame(width: 80)
								}
								if settings.koreanKeyboard {
									Text("Right Alt, 한/영, Shift+Space and Ctrl+Space toggle the host IME. Use Korean 101-key Type 1 on Windows. Overrides Option Key as Command during a stream.")
										.font(.footnote)
										.padding(8)
									CatItem("Backtick (~) as 한/영") {
										Toggle("", isOn: $settings.koreanBacktick)
											.frame(width: 80)
									}
									Text("Enable only if your keyboard sends ~ for 한/영. This also remaps the real backtick key.")
										.font(.footnote)
										.padding(8)
								}
								CatItem("Caps Lock as Esc / Fn (Experimental)") {
									Toggle("", isOn: $settings.capsEscapeFn)
										.frame(width: 80)
								}
								if settings.capsEscapeFn {
									Text("Tap Caps Lock for Esc. Hold Caps Lock with 1–9, 0, − or = for F1–F12. Other modifiers still work, e.g. Shift+Caps Lock+5 for Shift+F5. Replaces normal Caps Lock and overrides Option Key as Command during a stream. Turn off iPad's Caps Lock language switching if it intercepts the key.")
										.font(.footnote)
										.padding(8)
								}
							}
							CatTitle("Controller")
							CatList {
								CatItem("Legacy Gamepad Input") {
									Toggle("", isOn: $settings.legacyGamepadInput)
										.frame(width: 80)
								}
								Text("Off: the whole controller (sticks, triggers, buttons) is sent as one state, so analog sticks reach the host. Turn on only if buttons stop working with your host.")
									.font(.footnote)
									.padding(8)
							}
							CatTitle("Video")
							CatList {
								if AdaptiveDisplay.isDuo {
									CatItem("Adaptive Fullscreen") {
										Toggle("", isOn: $settings.adaptiveFullscreen)
											.frame(width: 80)
									}
									Text("Zoom to fill each desktop. Client Resolution uses the inner display in landscape. Changes apply to new sessions.")
										.font(.footnote)
										.padding(8)
								}
								CatItem("Renderer") {
									SegmentPicker(selection: $settings.renderer, options: [
										Choice("OpenGL", RendererType.opengl),
										Choice("Metal", RendererType.metal)
									])
									.frame(width: 165)
								}
								CatItem("Resolution") {
									MultiPicker(selection: $settings.resolution, options: resolutionChoices)
								}
								ResolutionIntervalSettings()
								CatItem("Bitrate") {
									MultiPicker(selection: $settings.bitrate, options: [Choice("Host Default", 0)] + ParsecResolution.bitrates.map { Choice("\($0) Mbps", $0) })
								}
								CatItem("Frame Rate") {
									MultiPicker(selection: $settings.preferredFramesPerSecond, options:
									[
										Choice("Auto (Device Max)", 0),
										Choice("120 FPS", 120),
										Choice("60 FPS", 60),
										Choice("30 FPS", 30)
									])
								}
								CatItem("Constant Frame Rate") {
									Toggle("", isOn: $settings.constantFps)
										.frame(width: 80)
								}
								CatItem("Picture") {
									MultiPicker(selection: $settings.videoScaling, options:
									[
										Choice("Fit", VideoScaling.fit),
										Choice("Fill", VideoScaling.fill),
										Choice("Stretch", VideoScaling.stretch)
									])
								}
								CatItem("Codec") {
									MultiPicker(selection: $settings.decoder, options:
									[
										Choice("H.264", DecoderPref.h264),
										Choice("Prefer H.265", DecoderPref.h265)
									])
								}
							}
							CatTitle("During a Stream")
							CatList {
								CatItem("Show Stream Stats") {
									Toggle("", isOn: $settings.alwaysShowStatus)
										.frame(width: 80)
								}
								CatItem("Show Render Stats") {
									Toggle("", isOn: $settings.showRenderStats)
										.frame(width: 80)
								}
								CatItem("Show Menu Button") {
									Toggle("", isOn: Binding(get: { !settings.noOverlay }, set: { settings.noOverlay = !$0 }))
										.frame(width: 80)
								}
								CatItem("Menu Edge Swipe") {
									MultiPicker(selection: $settings.menuSwipeEdge, options:
									[
										Choice("Off", MenuSwipeEdge.off),
										Choice("Left Edge", MenuSwipeEdge.left),
										Choice("Right Edge", MenuSwipeEdge.right)
									])
								}
								CatItem("Hide Status Bar") {
									Toggle("", isOn: $settings.hideStatusBar)
										.frame(width: 80)
								}
								CatItem("Picture in Picture") {
									Toggle("", isOn: $settings.enablePiP)
										.frame(width: 80)
								}
								CatItem("Background Audio") {
									Toggle("", isOn: $settings.backgroundAudio)
										.frame(width: 80)
								}
								CatItem("Start Muted") {
									Toggle("", isOn: $settings.startMuted)
										.frame(width: 80)
								}
								CatItem("Sync Clipboard") {
									Toggle("", isOn: $settings.clipboardSync)
										.frame(width: 80)
								}
							}
							CatTitle("Developer")
							CatList {
								CatItem("Auto Reconnect") {
									Toggle("", isOn: $settings.autoReconnect)
										.frame(width: 80)
								}
								if settings.autoReconnect {
									CatItem("Show Reconnect Errors") {
										Toggle("", isOn: $settings.errorPrompts)
											.frame(width: 80)
									}
								}
								CatItem("Show Connection Log") {
									Toggle("", isOn: $settings.showConnectionLog)
										.frame(width: 80)
								}
								CatItem("Connection Log") {
									Button(action: shareConnectionLog) {
										Text("Share")
											.foregroundColor(Color("AccentColor"))
									}
								}
							}
							Text(getVersionInfo())
								.multilineTextAlignment(.center)
								.opacity(0.5)
								.padding()
						}
					}
                    .foregroundColor(Color("Foreground"))
				}
				.frame(maxWidth: 720)
				.background(Rectangle().fill(Color("BackgroundGray")))
				.cornerRadius(8)
				.padding()
			}
		}
        .preferredColorScheme(appScheme)
		.scaleEffect(visible ? 1 : 0, anchor: .zero)
	}

	func saveAndExit() {
		// SettingsHandler.renderer = renderer
		withAnimation(.easeInOut(duration: 0.24)) {
			visible = false
		}
	}

	func shareConnectionLog() {
		let stamp = DateFormatter()
		stamp.locale = Locale(identifier: "en_US_POSIX")
		stamp.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
		let name = DateFormatter()
		name.locale = Locale(identifier: "en_US_POSIX")
		name.dateFormat = "yyyy-MM-dd-HHmmss"
		let device = UIDevice.current
		let reports = DiagnosticReports.shared.files
		let header = "OpenParsec \(getVersionInfo()), \(device.model) on \(device.systemName) \(device.systemVersion), \(stamp.string(from: Date()))" + (reports.isEmpty ? "" : ", \(reports.count) crash or hang reports attached")
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("OpenParsec-\(name.string(from: Date())).log")
		guard (try? ConnectionLog.shared.export(header: header).write(to: url, atomically: true, encoding: .utf8)) != nil,
			  var top = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController else { return }
		while let presented = top.presentedViewController { top = presented }
		let sheet = UIActivityViewController(activityItems: [url] + reports, applicationActivities: nil)
		sheet.popoverPresentationController?.sourceView = top.view
		sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
		sheet.popoverPresentationController?.permittedArrowDirections = []
		top.present(sheet, animated: true)
	}

	func getVersionInfo() -> String {
		let info = Bundle.main.infoDictionary
		let version = info?["CFBundleShortVersionString"] as? String ?? "Unknown version"
		let commit = info?["GitCommitInfo"] as? String ?? "Unknown commit"
		return "Version \(version)-\(commit)"
	}
}

private struct ResolutionIntervalSettings: View {
	@ObservedObject private var settings = SettingsStore.shared
	@ObservedObject private var workspace = DesktopWorkspace.shared
	@State private var selectedHostID: String?

	private var hosts: [(id: String, name: String)] {
		var choices = workspace.hosts.map { (id: $0.id, name: $0.hostname) }
		if let primaryID = workspace.primaryID, !choices.contains(where: { $0.id == primaryID }) {
			choices.insert((id: primaryID, name: "Connected Computer"), at: 0)
		}
		return choices
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Stepper(value: $settings.defaultResolutionInterval, in: 0...60) {
				VStack(alignment: .leading, spacing: 2) {
					Text("Automatic Resolution Cooldown")
					Text(description(settings.defaultResolutionInterval)).font(.caption).foregroundColor(.secondary)
				}
			}
			.accessibilityValue(description(settings.defaultResolutionInterval))
			.accessibilityHint("Zero removes the cooldown. Automatic resolution changes remain enabled.")
			Text("Minimum time between automatic resolution changes when using Client Resolution. Zero means no limit.")
				.font(.caption)
				.foregroundColor(.secondary)
			if !hosts.isEmpty {
				Picker("Computer Override", selection: $selectedHostID) {
					Text("Choose Computer").tag(String?.none)
					ForEach(hosts, id: \.id) { host in
						Text(host.name).tag(Optional(host.id))
					}
				}
				.pickerStyle(.menu)
				if let hostID = selectedHostID {
					let override = settings.resolutionIntervalOverride(for: hostID)
					let seconds = override ?? settings.defaultResolutionInterval
					Stepper(value: Binding(get: {
						settings.resolutionIntervalOverride(for: hostID) ?? settings.defaultResolutionInterval
					}, set: { settings.setResolutionIntervalOverride($0, for: hostID) }), in: 0...60) {
						VStack(alignment: .leading, spacing: 2) {
							Text("Computer Cooldown")
							Text(override == nil ? "Default: \(description(seconds))" : description(seconds))
								.font(.caption).foregroundColor(.secondary)
						}
					}
					.accessibilityValue(override == nil ? "Default: \(description(seconds))" : description(seconds))
					.accessibilityHint("Adjust to save a cooldown for the selected computer. Zero removes the cooldown and keeps automatic resolution changes enabled.")
					if override != nil {
						Button("Use Default (\(description(settings.defaultResolutionInterval)))") {
							settings.setResolutionIntervalOverride(nil, for: hostID)
						}
						.accessibilityHint("Removes the selected computer's override.")
					}
				}
			}
		}
		.padding(.horizontal)
		.padding(.vertical, 4)
		.onAppear {
			if selectedHostID == nil { selectedHostID = workspace.primaryID ?? hosts.first?.id }
		}
		.onChange(of: workspace.primaryID) { primaryID in
			if selectedHostID == nil { selectedHostID = primaryID ?? hosts.first?.id }
		}
	}

	private func description(_ seconds: Int) -> String {
		seconds == 0 ? "No limit" : "\(seconds) \(seconds == 1 ? "second" : "seconds")"
	}
}

struct SettingsView_Previews: PreviewProvider {
	@State static var value: Bool = true

	static var previews: some View {
		SettingsView(visible: $value)
	}
}
