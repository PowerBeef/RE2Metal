import GameController
import Observation

/// Everything the player can hold: controllers on both systems, touch on iPhone and
/// iPad, keyboard and mouse on the Mac.
///
/// While a game runs, the runtime reads the controller itself, once per frame. This
/// class looks after the rest: which controller is in use, the pause button, moving
/// through the app's own menus, and passing on the other devices.
@MainActor @Observable
final class InputHub {
    enum MenuMove { case left, right, up, down, confirm, cancel, options }

    /// The controller last touched, if one is connected.
    private(set) var controller: GCController?
    /// Whether it is what the player holds: true from the moment it connects until the
    /// screen is touched, and again as soon as one of its buttons is pressed.
    var usesController = false { didSet { chooseAim() } }
    @ObservationIgnored var onPause: () -> Void = {}
    /// Receives moves while no game is running, for the app's own menus.
    @ObservationIgnored var onMenu: (MenuMove) -> Void = { _ in }
    /// Receives them instead while the options are open.
    @ObservationIgnored var onOptions: ((MenuMove) -> Void)?
    /// Off while a menu of the app is in front. Turning it off lets go of everything.
    @ObservationIgnored var isPlaying = false { didSet {
        if isPlaying { spent = touchHeld; hidePointer() } else { release() }
    } }
    @ObservationIgnored let rumble = Rumble()
    /// What the buttons mean to the game at the moment.
    var situation = GameSituation.menus

    @ObservationIgnored private var controllerHeld: PadButtons = []
    @ObservationIgnored private var touchHeld: PadButtons = []
    /// Touched for a menu of the app and not let go since: the thumb that chose "Resume" must
    /// not fire as well. The runtime sees to the same for controllers.
    @ObservationIgnored private var spent: PadButtons = []
    @ObservationIgnored private var repeating: Task<Void, Never>?
    @ObservationIgnored private var pauseHeld = false

    init() {
        let center = NotificationCenter.default
        for change in [Notification.Name.GCControllerDidBecomeCurrent, .GCControllerDidStopBeingCurrent, .GCControllerDidDisconnect] {
            center.addObserver(forName: change, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.useCurrentController() }
            }
        }
        useCurrentController()
        chooseAim()
        Runtime.setFeedback { [weak self] what, strength in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.rumble.play(what, strength: strength, on: self.usesController ? self.controller : nil)
            }
        }
        Runtime.setSituation { [weak self] now in MainActor.assumeIsolated { self?.situation = now } }
    }

    /// Aiming with a thumb on glass is hard, so the game does it as in its Arrange Mode for
    /// as long as touch is in use. With a controller, and on the Mac, the mode decides.
    private func chooseAim() {
        #if os(iOS)
        Runtime.setAutoAim(!usesController)
        #endif
    }

    // MARK: Controllers

    private func useCurrentController() {
        let current = GCController.current
        guard current !== controller else { return }
        controller?.input.elementValueDidChangeHandler = nil
        controller = current
        controllerHeld = []
        pauseHeld = false
        repeating?.cancel()
        guard let current else {
            // Its battery ran out, or it was switched off in the middle of a fight.
            if usesController, isPlaying { onPause() }
            usesController = false
            return
        }
        current.input.elementValueDidChangeHandler = { [weak self] input, _ in
            MainActor.assumeIsolated { self?.changed(input) }
        }
        usesController = true
    }

    private func changed(_ input: any GCDevicePhysicalInput) {
        let state = input.capture()
        let pause = state.buttons[.menu]?.pressedInput.isPressed ?? false
        let buttons = Runtime.buttons(of: state)
        if pause || !buttons.isEmpty {
            hidePointer()
            if !usesController { usesController = true }
        }
        if pause, !pauseHeld { onPause() }
        pauseHeld = pause
        let before = controllerHeld
        controllerHeld = buttons
        if !isPlaying { navigate(buttons, before) }
        if Self.direction(buttons) != Self.direction(before) { repeatInOptions(Self.direction(buttons)) }
    }

    /// Out of the picture until the mouse moves again. Keys do the same in `SurfaceView`.
    private func hidePointer() {
        #if os(macOS)
        NSCursor.setHiddenUntilMouseMoves(true)
        #endif
    }

    private static func direction(_ buttons: PadButtons) -> MenuMove? {
        // A stick pushed to the side often points up or down a little as well.
        if buttons.contains(.left) { .left } else if buttons.contains(.right) { .right } else if buttons.contains(.up) { .up } else if buttons.contains(.down) { .down } else { nil }
    }

    /// Sliders have many steps, so there a direction that is held goes on by itself.
    private func repeatInOptions(_ move: MenuMove?) {
        repeating?.cancel()
        guard let move, onOptions != nil else { return }
        repeating = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled, let onOptions = self?.onOptions {
                onOptions(move)
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    /// Turns what one device has newly pressed into moves for the app's own menus.
    private func navigate(_ buttons: PadButtons, _ before: PadButtons = []) {
        let pressed = buttons.subtracting(before), send = onOptions ?? onMenu
        if let move = Self.direction(buttons), move != Self.direction(before) { send(move) }
        if pressed.contains(.action) { send(.confirm) } else if pressed.contains(.run) { send(.cancel) } else if pressed.contains(.options) { send(.options) }
    }

    /// The symbol printed on this very controller, or the usual one.
    func symbol(_ button: GCButtonElementName, else usual: String) -> String {
        controller?.input.buttons[button]?.sfSymbolsName ?? usual
    }

    // MARK: Touch, keyboard and mouse

    /// Replaces what one device is holding down. `stick` is the one drawn for touch, 1 at its edge, y down.
    func hold(_ buttons: PadButtons, stick: CGSize = .zero, from source: PadSource) {
        guard source == .touch else {
            if isPlaying { Runtime.hold(buttons, from: source) }
            return
        }
        let before = touchHeld
        touchHeld = buttons
        if isPlaying {
            spent.formIntersection(buttons)
            Runtime.hold(buttons.subtracting(spent), from: .touch)
            let counts = spent.isDisjoint(with: [.up, .down, .left, .right])
            Runtime.point(x: counts ? Float(stick.width) : 0, y: counts ? Float(-stick.height) : 0)
        } else { navigate(buttons, before) }
    }

    private func release() {
        for source in [PadSource.touch, .keyboard, .mouse] { Runtime.hold([], from: source) }
        Runtime.point(x: 0, y: 0)
        #if os(macOS)
        for key in rawKeys { Runtime.setKey(key, down: false) }
        rawKeys = []
        keyButtons = []
        mouseButtons = []
        #endif
    }

    #if os(macOS)
    @ObservationIgnored private var rawKeys: Set<UInt8> = []
    @ObservationIgnored private var keyButtons: Set<String> = []
    @ObservationIgnored private var mouseButtons: PadButtons = []

    /// Keys the app gives a meaning. All others reach the game as they are, which
    /// keeps its original layout (C V X Z) and its key configuration screen working.
    private static let keys: [String: PadButtons] = [
        "w": .up, "s": .down, "a": .left, "d": .right,
        "return": .action, "space": .action, "e": .action, "shift": .run, "option": .aim, "q": .aim,
        "tab": .inventory, "i": .inventory, "m": .map, "o": .options,
    ]
    private static let arrows: [String: UInt8] = ["left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28]

    /// `name` is the key's letter in lower case, or a word for other keys.
    func keyboard(_ name: String, down: Bool) -> Bool {
        if name == "escape" {
            if down { onPause() }
        } else if let button = Self.keys[name] {
            guard isPlaying else { return down && menu(button) }
            if down { keyButtons.insert(name) } else { keyButtons.remove(name) }
            hold(keyButtons.reduce(into: []) { $0.formUnion(Self.keys[$1]!) }, from: .keyboard)
        } else if let code = Self.arrows[name] ?? Self.letterOrDigit(name) {
            guard isPlaying else {
                let moves: [UInt8: PadButtons] = [0x25: .left, 0x26: .up, 0x27: .right, 0x28: .down]
                return down && moves[code].map(menu) == true
            }
            if down { rawKeys.insert(code) } else { rawKeys.remove(code) }
            Runtime.setKey(code, down: down)
        } else { return false }
        return true
    }

    private func menu(_ button: PadButtons) -> Bool {
        navigate(button)
        return true
    }

    private static func letterOrDigit(_ name: String) -> UInt8? {
        guard name.count == 1, let code = name.uppercased().first?.asciiValue, (0x30...0x39).contains(code) || (0x41...0x5A).contains(code) else { return nil }
        return code
    }

    func mouse(_ button: PadButtons, down: Bool) {
        if down { mouseButtons.formUnion(button) } else { mouseButtons.subtract(button) }
        hold(mouseButtons, from: .mouse)
    }
    #endif
}
