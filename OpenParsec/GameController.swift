import UIKit
import GameController
import ParsecSDK

class GamepadController {

    private let maximumControllerCount: Int = 1
    private(set) var controllers = Set<GCController>()
	private(set) var mice = Set<GCMouse>()
	private var lastStickAt: TimeInterval = 0
	private var lastState: GamepadSnapshot?
    // private var panRecognizer: UIPanGestureRecognizer!
    weak var delegate: InputManagerDelegate?

    public func viewDidLoad() {

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(self.didConnectController),
                                               name: NSNotification.Name.GCControllerDidConnect,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(self.didDisconnectController),
                                               name: NSNotification.Name.GCControllerDidDisconnect,
                                               object: nil)

		NotificationCenter.default.addObserver(self,
											   selector: #selector(self.didMouseConnectController),
											   name: NSNotification.Name.GCMouseDidConnect,
											   object: nil)
		NotificationCenter.default.addObserver(self,
											   selector: #selector(self.didMouseDisconnectController),
											   name: NSNotification.Name.GCMouseDidDisconnect,
											   object: nil)

        GCController.startWirelessControllerDiscovery {}
		self.registerControllerHandler()
		self.registerMouseHandler()

    }

    func registerControllerHandler() {
		for controller in GCController.controllers() {
			if !controllers.contains(controller) {
				guard controllers.count < maximumControllerCount else { continue }
				controllers.insert(controller)
				lastStickAt = 0
				lastState = nil
				appNote("[gamepad] connected \(controller.vendorName ?? "unknown"), \(controller.productCategory), extended \(controller.extendedGamepad != nil), input \(SettingsHandler.legacyGamepadInput ? "legacy" : "state")")
			}

			delegate?.inputManager(self, didConnect: controller)

			controller.extendedGamepad?.dpad.left.pressedChangedHandler =      { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_DPAD_LEFT, pressed) }
			controller.extendedGamepad?.dpad.right.pressedChangedHandler =     { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_DPAD_RIGHT, pressed) }
			controller.extendedGamepad?.dpad.up.pressedChangedHandler =        { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_DPAD_UP, pressed) }
			controller.extendedGamepad?.dpad.down.pressedChangedHandler =      { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_DPAD_DOWN, pressed) }

			// buttonA is labeled "X" (blue) on PS4 controller
			controller.extendedGamepad?.buttonA.pressedChangedHandler =        { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_A, pressed) }
			// buttonB is labeled "circle" (red) on PS4 controller
			controller.extendedGamepad?.buttonB.pressedChangedHandler =        { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_B, pressed) }
			// buttonX is labeled "square" (pink) on PS4 controller
			controller.extendedGamepad?.buttonX.pressedChangedHandler =        { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_X, pressed) }
			// buttonY is labeled "triangle" (green) on PS4 controller
			controller.extendedGamepad?.buttonY.pressedChangedHandler =        { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_Y, pressed) }

			// buttonOptions is labeled "SHARE" on PS4 controller
			controller.extendedGamepad?.buttonOptions?.pressedChangedHandler = { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_BACK, pressed) }
			// buttonMenu is labeled "OPTIONS" on PS4 controller
			controller.extendedGamepad?.buttonMenu.pressedChangedHandler =     { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_START, pressed) }

			controller.extendedGamepad?.leftShoulder.pressedChangedHandler =   { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_LSHOULDER, pressed) }
			controller.extendedGamepad?.rightShoulder.pressedChangedHandler =  { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_RSHOULDER, pressed) }

			// controller.extendedGamepad?.leftTrigger.PressedChangedHandler =    { (button, value, pressed) in self.triggerButtonChangedHandler(GAMEPAD_AXIS_TRIGGERL, pressed) }
			controller.extendedGamepad?.leftTrigger.valueChangedHandler =      { [weak self] (_, value, pressed) in self?.triggerChangedHandler(GAMEPAD_AXIS_TRIGGERL, value, pressed) }
			// controller.extendedGamepad?.rightTrigger.pressedChangedHandler =   { (button, value, pressed) in self.triggerButtonChangedHandler(GAMEPAD_AXIS_TRIGGERR, pressed) }
			controller.extendedGamepad?.rightTrigger.valueChangedHandler =     { [weak self] (_, value, pressed) in self?.triggerChangedHandler(GAMEPAD_AXIS_TRIGGERR, value, pressed) }

			controller.extendedGamepad?.leftThumbstick.valueChangedHandler =   { [weak self] (_, xvalue, yvalue) in self?.thumbLstickChangedHandler(xvalue, yvalue) }
			controller.extendedGamepad?.rightThumbstick.valueChangedHandler =  { [weak self] (_, xvalue, yvalue) in self?.thumbRstickChangedHandler(xvalue, yvalue) }

			controller.extendedGamepad?.leftThumbstickButton?.pressedChangedHandler =  { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_LSTICK, pressed) }
			controller.extendedGamepad?.rightThumbstickButton?.pressedChangedHandler = { [weak self] (_, _, pressed) in self?.buttonChangedHandler(GAMEPAD_BUTTON_RSTICK, pressed) }

			// Fires after any element changes. Sends the whole pad as one MESSAGE_GAMEPAD_STATE:
			// Windows hosts drop per-axis thumbstick messages (#136), but apply full states.
			controller.extendedGamepad?.valueChangedHandler = { [weak self] (gamepad, _) in self?.sendState(gamepad) }
		}

	}

	func registerMouseHandler() {
		for mouse in GCMouse.mice() {
			mice.insert(mouse)
			mouse.mouseInput?.leftButton.pressedChangedHandler = {(_: GCControllerButtonInput, _: Float, pressed: Bool) in
				guard DesktopWorkspace.shared.primaryInput else { return }
				CParsec.sendMouseClickMessage(MOUSE_L, pressed)
				}
			mouse.mouseInput?.rightButton?.pressedChangedHandler = {(_: GCControllerButtonInput, _: Float, pressed: Bool) in
				// pointer-lock toggles on the connect/disconnect view swap can synthesize a button edge
				// with no real input — dont forward it unless a session is actually live
				guard DesktopWorkspace.shared.primaryInput else { return }
				CParsec.sendMouseClickMessage(MOUSE_R, pressed)
				}
			mouse.mouseInput?.middleButton?.pressedChangedHandler = {(_: GCControllerButtonInput, _: Float, pressed: Bool) in
				guard DesktopWorkspace.shared.primaryInput else { return }
				CParsec.sendMouseClickMessage(MOUSE_MIDDLE, pressed)
				}
			for (index, button) in (mouse.mouseInput?.auxiliaryButtons ?? []).prefix(2).enumerated() {
				let target = index == 0 ? MOUSE_X1 : MOUSE_X2
				button.pressedChangedHandler = {(_: GCControllerButtonInput, _: Float, pressed: Bool) in
					guard DesktopWorkspace.shared.primaryInput else { return }
					CParsec.sendMouseClickMessage(target, pressed)
				}
			}
			mouse.mouseInput?.mouseMovedHandler={(_: GCMouseInput, v: Float, v2: Float) in
				guard DesktopWorkspace.shared.primaryInput else { return }
				CParsec.sendMouseDelta(Int32(v/1.25 * Float(SettingsHandler.mouseSensitivity)), Int32(-v2/1.25 * Float(SettingsHandler.mouseSensitivity)))
				}
			var accumulatedScrollX: Float = 0
			mouse.mouseInput?.scroll.yAxis.valueChangedHandler = {(_: GCControllerAxisInput, value: Float) in
				guard DesktopWorkspace.shared.primaryInput else { return }
				accumulatedScrollX += SettingsHandler.reverseScrollDirection ? -value : value
				let wheelX = Int32(accumulatedScrollX)
				accumulatedScrollX -= Float(wheelX)
				if wheelX != 0 {
					CParsec.sendWheelMsg(x: wheelX, y: 0)
				}
			}
			var accumulatedScrollY: Float = 0
			mouse.mouseInput?.scroll.xAxis.valueChangedHandler = {(_: GCControllerAxisInput, value: Float) in
				guard DesktopWorkspace.shared.primaryInput else { return }
				accumulatedScrollY += SettingsHandler.reverseScrollDirection ? -value : value
				let wheelY = Int32(accumulatedScrollY)
				accumulatedScrollY -= Float(wheelY)
				if wheelY != 0 {
					CParsec.sendWheelMsg(x: 0, y: wheelY)
				}
			}
		}
	}

	@objc func didMouseConnectController(_ notification: Notification) {
		self.registerMouseHandler()
	}

	@objc func didMouseDisconnectController(_ notification: Notification) {
		guard let mouse = notification.object as? GCMouse else { return }
		mice.remove(mouse)
	}

    @objc func didConnectController(_ notification: Notification) {

        // guard controllers.count < maximumControllerCount else { return }
        // let controller = notification.object as! GCController
        self.registerControllerHandler()
    }

    @objc func didDisconnectController(_ notification: Notification) {

        guard let controller = notification.object as? GCController, controllers.remove(controller) != nil else { return }
		lastState = nil

        delegate?.inputManager(self, didDisconnect: controller)
		CParsec.sendGameControllerUnplugMessage(controllerId: 1)
		DispatchQueue.main.async { [weak self] in self?.registerControllerHandler() }
    }

	func ButtonFloatToParsecInt(_ value: Float) -> Int16 {
	    let newval: Float = (65535.0*value-1.0)/2.0
		return Int16(newval)
	}

    func buttonChangedHandler(_ button: ParsecGamepadButton, _ pressed: Bool) {
		guard DesktopWorkspace.shared.primaryInput, SettingsHandler.legacyGamepadInput else { return }
        CParsec.sendGameControllerButtonMessage(controllerId: 1, button, pressed: pressed)
    }

	// func triggerButtonChangedHandler(_ button: ParsecGamepadAxis, _ pressed: Bool) {
        // CParsec.sendGameControllerTriggerButtonMessage(controllerId:1, button, pressed)
    // }

    func triggerChangedHandler(_ button: ParsecGamepadAxis, _ value: Float, _ pressed: Bool) {
		guard DesktopWorkspace.shared.primaryInput, SettingsHandler.legacyGamepadInput else { return }
        CParsec.sendGameControllerAxisMessage(controllerId: 1, button, ButtonFloatToParsecInt(value))
    }

	struct GamepadSnapshot: Equatable {
		var buttons: UInt16
		var thumbLX: Int16, thumbLY: Int16, thumbRX: Int16, thumbRY: Int16
		var leftTrigger: UInt8, rightTrigger: UInt8
	}

	// XInput layout: thumbsticks -32768...32767 with Y up positive (GameController's sign too), triggers 0...255
	static func thumbValue(_ value: Float) -> Int16 {
		guard value.isFinite else { return 0 }
		return Int16((min(max(value, -1), 1) * 32767).rounded())
	}

	static func triggerValue(_ value: Float) -> UInt8 {
		guard value.isFinite else { return 0 }
		return UInt8((min(max(value, 0), 1) * 255).rounded())
	}

	static func snapshot(of gamepad: GCExtendedGamepad) -> GamepadSnapshot {
		var buttons: UInt16 = 0
		func press(_ pressed: Bool?, _ flag: ParsecGamepadState) {
			if pressed == true { buttons |= UInt16(truncatingIfNeeded: flag.rawValue) }
		}
		press(gamepad.dpad.up.isPressed, GAMEPAD_STATE_DPAD_UP)
		press(gamepad.dpad.down.isPressed, GAMEPAD_STATE_DPAD_DOWN)
		press(gamepad.dpad.left.isPressed, GAMEPAD_STATE_DPAD_LEFT)
		press(gamepad.dpad.right.isPressed, GAMEPAD_STATE_DPAD_RIGHT)
		press(gamepad.buttonMenu.isPressed, GAMEPAD_STATE_START)
		press(gamepad.buttonOptions?.isPressed, GAMEPAD_STATE_BACK)
		press(gamepad.leftThumbstickButton?.isPressed, GAMEPAD_STATE_LEFT_THUMB)
		press(gamepad.rightThumbstickButton?.isPressed, GAMEPAD_STATE_RIGHT_THUMB)
		press(gamepad.leftShoulder.isPressed, GAMEPAD_STATE_LEFT_SHOULDER)
		press(gamepad.rightShoulder.isPressed, GAMEPAD_STATE_RIGHT_SHOULDER)
		press(gamepad.buttonA.isPressed, GAMEPAD_STATE_A)
		press(gamepad.buttonB.isPressed, GAMEPAD_STATE_B)
		press(gamepad.buttonX.isPressed, GAMEPAD_STATE_X)
		press(gamepad.buttonY.isPressed, GAMEPAD_STATE_Y)
		return GamepadSnapshot(
			buttons: buttons,
			thumbLX: thumbValue(gamepad.leftThumbstick.xAxis.value),
			thumbLY: thumbValue(gamepad.leftThumbstick.yAxis.value),
			thumbRX: thumbValue(gamepad.rightThumbstick.xAxis.value),
			thumbRY: thumbValue(gamepad.rightThumbstick.yAxis.value),
			leftTrigger: triggerValue(gamepad.leftTrigger.value),
			rightTrigger: triggerValue(gamepad.rightTrigger.value))
	}

	func sendState(_ gamepad: GCExtendedGamepad) {
		guard DesktopWorkspace.shared.primaryInput else {
			lastState = nil
			return
		}
		guard !SettingsHandler.legacyGamepadInput else { return }
		let state = Self.snapshot(of: gamepad)
		guard state != lastState else { return }
		lastState = state
		CParsec.sendGameControllerStateMessage(controllerId: 1, buttons: state.buttons,
			thumbLX: state.thumbLX, thumbLY: state.thumbLY, thumbRX: state.thumbRX, thumbRY: state.thumbRY,
			leftTrigger: state.leftTrigger, rightTrigger: state.rightTrigger)
	}

    func noteStick(_ xvalue: Float, _ yvalue: Float) {
		guard abs(xvalue) > 0.3 || abs(yvalue) > 0.3 else { return }
		let now = ProcessInfo.processInfo.systemUptime
		if now - lastStickAt > 10 { appNote("[gamepad] stick input reached the app, sent as \(SettingsHandler.legacyGamepadInput ? "axis events" : "full state")") }
		lastStickAt = now
	}

    func thumbLstickChangedHandler(_ xvalue: Float, _ yvalue: Float) {
		guard DesktopWorkspace.shared.primaryInput else { return }
		noteStick(xvalue, yvalue)
		guard SettingsHandler.legacyGamepadInput else { return }
        CParsec.sendGameControllerAxisMessage(controllerId: 1, GAMEPAD_AXIS_LX, ButtonFloatToParsecInt(xvalue))
		CParsec.sendGameControllerAxisMessage(controllerId: 1, GAMEPAD_AXIS_LY, ButtonFloatToParsecInt(-yvalue))

    }

	func thumbRstickChangedHandler(_ xvalue: Float, _ yvalue: Float) {
		guard DesktopWorkspace.shared.primaryInput else { return }
		noteStick(xvalue, yvalue)
		guard SettingsHandler.legacyGamepadInput else { return }
        CParsec.sendGameControllerAxisMessage(controllerId: 1, GAMEPAD_AXIS_RX, ButtonFloatToParsecInt(xvalue))
		CParsec.sendGameControllerAxisMessage(controllerId: 1, GAMEPAD_AXIS_RY, ButtonFloatToParsecInt(-yvalue))
    }

}

protocol InputManagerDelegate: AnyObject {
    func inputManager(_ manager: GamepadController, didConnect controller: GCController)
    func inputManager(_ manager: GamepadController, didDisconnect controller: GCController)
}
