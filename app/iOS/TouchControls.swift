import SwiftUI

/// Where picture and controls go. Worked out from the window's shape alone, so it
/// holds for any iPhone or iPad, folded, turned or sharing the screen.
struct PlayLayout: Equatable {
    /// Places for buttons. What a place does depends on the situation in the game.
    enum Control: CaseIterable, Identifiable {
        case main, second, aim, status, map, pause
        var id: Self { self }

        /// The game needs few buttons at once but some of them together, so those lie
        /// under one thumb and change their meaning with the situation. `nil`: no use now.
        func face(_ place: Place) -> Face? {
            switch (self, place) {
            case (.main, .selection), (.main, .pause), (.main, .game(.menus)): Face("OK", "checkmark", .action)
            case (.main, .game(.walking)): Face("Action", "hand.raised.fill", .action)
            case (.main, .game): Face("Fire", "burst.fill", .action)
            case (.second, .pause), (.second, .game(.menus)): Face("Back", "arrow.uturn.backward", .run)
            case (.second, .game(.walking)): Face("Run", "figure.run", .run)
            case (.second, .game(.targeting)): Face("Target", "arrow.left.arrow.right", .target)
            case (.second, _): nil  // running means nothing with the weapon raised
            case (.pause, .selection): Face("Options", "gearshape.fill", [])
            case (.pause, .pause): Face("Resume", "play.fill", [])
            case (.pause, .game): Face("Pause", "pause.fill", [])
            case (_, .selection), (_, .pause), (.aim, .game(.menus)): nil
            case (.aim, .game): Face("Aim", "scope", .aim)
            case (.status, .game): Face("Items", "bag.fill", .inventory)
            case (.map, .game): Face("Map", "map.fill", .map)
            }
        }
    }
    /// What is in front of the player. The app's own two menus take the same controls as the game.
    enum Place: Equatable { case selection, pause, game(GameSituation) }
    struct Face {
        let title: LocalizedStringKey, symbol: String, button: PadButtons
        init(_ title: LocalizedStringKey, _ symbol: String, _ button: PadButtons) { (self.title, self.symbol, self.button) = (title, symbol, button) }
    }
    struct Spot: Equatable {
        var center: CGPoint, diameter: CGFloat
        /// 1 at the edge.
        func distance(_ p: CGPoint) -> CGFloat { hypot(p.x - center.x, p.y - center.y) / (diameter / 2) }
    }

    let picture: CGRect
    let stick: Spot
    /// Where a thumb may land to take the stick, and where its middle is then drawn.
    let stickArea: CGRect, stickRange: CGRect
    let spots: [Control: Spot]

    init(size: CGSize, safe: EdgeInsets, showsControls: Bool, fills: Bool) {
        let w = size.width, h = size.height
        if w >= h {
            let pw = min(w, h * 4 / 3)
            picture = GameScreen<EmptyView>.picture(in: size, fills: fills, scale: 1)
            let bar = (w - pw) / 2, unit = min(h / 402, 1.35)
            let bottom = h - max(safe.bottom, 20)
            let small = 46 * unit, top = max(safe.top, 16) + small / 2, gap = 8 * unit

            // The stick stays off the picture wherever there is room for it at the side. It may use
            // the corner below the island: that is glass like any other.
            let beside = !fills && bar >= 116 * unit
            let d = beside ? min(132 * unit, bar - gap - 12) : 138 * unit
            let left = beside ? bar - gap - d / 2 : max(safe.leading + d / 2 + 2, d / 2 + 16)
            stick = Spot(center: CGPoint(x: left, y: bottom - d / 2), diameter: d)
            stickArea = CGRect(x: 0, y: 0, width: beside ? left + d * 0.62 : w * 0.45, height: h)
            stickRange = CGRect(x: d / 2 + 4, y: d / 2 + 4, width: beside ? left - d / 2 - 4 : w * 0.45, height: h - d - 8)

            // A fan around the right thumb: the button used most where it rests, the two that go
            // together with it one roll away. They may lie over the picture's corner.
            let main = CGPoint(x: w - 100 * unit, y: bottom - 62 * unit), away = 98 * unit
            func around(_ degrees: CGFloat) -> CGPoint {
                CGPoint(x: main.x + away * cos(degrees * .pi / 180), y: main.y - away * sin(degrees * .pi / 180))
            }
            let status = beside ? bar - gap - small * 1.5 - 12 * unit : max(safe.leading + small / 2 + 6, small / 2 + 16)
            spots = [
                .main: Spot(center: main, diameter: 92 * unit),
                .aim: Spot(center: around(98), diameter: 72 * unit),
                .second: Spot(center: around(178), diameter: 72 * unit),
                .pause: Spot(center: CGPoint(x: w - 100 * unit, y: top), diameter: small),
                .status: Spot(center: CGPoint(x: status, y: top), diameter: small),
                .map: Spot(center: CGPoint(x: status + small + 12 * unit, y: top), diameter: small),
            ]
        } else {
            // The app is landscape only, but an unfolded iPhone or a tall iPad window
            // ignores that. There the picture goes on top, the controls below it.
            let ph = w * 3 / 4, top = max(safe.top, 12), below = top + ph
            let room = h - max(safe.bottom, 16) - below, unit = min(w / 402, room / 430, 1.5)
            picture = showsControls || fills ? CGRect(x: 0, y: top, width: w, height: ph) : CGRect(x: 0, y: (h - ph) / 2, width: w, height: ph)
            let middle = below + room * 0.6, right = w - 24 * unit, d = 156 * unit
            stick = Spot(center: CGPoint(x: 24 * unit + d / 2, y: middle), diameter: d)
            stickArea = CGRect(x: 0, y: below, width: w / 2, height: h - below)
            stickRange = CGRect(x: d / 2, y: below + d / 2, width: w / 2 - d / 2, height: max(h - below - d, 0))
            let row = below + 40 * unit, small = 48 * unit
            spots = [
                .status: Spot(center: CGPoint(x: 24 * unit + small / 2, y: row), diameter: small),
                .map: Spot(center: CGPoint(x: 24 * unit + small * 1.8, y: row), diameter: small),
                .pause: Spot(center: CGPoint(x: right - small / 2, y: row), diameter: small),
                .main: Spot(center: CGPoint(x: right - 48 * unit, y: middle + 34 * unit), diameter: 96 * unit),
                .second: Spot(center: CGPoint(x: right - 138 * unit, y: middle + 54 * unit), diameter: 72 * unit),
                .aim: Spot(center: CGPoint(x: right - 84 * unit, y: middle - 62 * unit), diameter: 72 * unit),
            ]
        }
    }
}

struct TouchControls: View {
    let layout: PlayLayout
    let input: InputHub
    let settings: GameSettings
    let place: PlayLayout.Place
    @State private var touches = TouchState()
    private var plays: Bool { if case .game = place { true } else { false } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            stick
            ForEach(PlayLayout.Control.allCases) { control in
                if let face = control.face(place) { button(control, face).transition(.opacity) }
            }
            TouchPad(layout: layout, place: place, state: touches, input: input, haptics: settings.haptics, modern: settings.modernControls)
                .accessibilityHidden(!plays)  // VoiceOver uses the app's menus themselves
        }
        .animation(.easeOut(duration: 0.15), value: place)
        .onDisappear { touches.letGo() }
    }

    private var stick: some View {
        let d = layout.stick.diameter, knob = d * 0.44, runs = touches.runs
        return ZStack {
            Circle().fill(.white.opacity(0.07)).strokeBorder(.white.opacity(runs ? 0.95 : 0.35), lineWidth: runs ? 4 : 1.5)
            ForEach(0..<4) { i in
                Image(systemName: "chevron.compact.up").font(.system(size: d * 0.13, weight: .bold)).foregroundStyle(.white.opacity(0.4))
                    .offset(y: -d * 0.40).rotationEffect(.degrees(Double(i) * 90))
            }
            Circle().fill(.white.opacity(touches.stickHeld ? 0.7 : 0.38)).frame(width: knob, height: knob)
                .overlay { if runs { Image(systemName: "figure.run").font(.system(size: knob * 0.5, weight: .semibold)).foregroundStyle(.black) } }
                .offset(x: touches.stick.width * (d - knob) / 2, y: touches.stick.height * (d - knob) / 2)
        }
        .frame(width: d, height: d)
        .position(touches.stickBase ?? layout.stick.center)
        .opacity(settings.touchOpacity)
        .accessibilityHidden(true)
    }

    private func button(_ control: PlayLayout.Control, _ face: PlayLayout.Face) -> some View {
        let spot = layout.spots[control]!, on = touches.pressed[control] != nil, big = spot.diameter > 60
        return VStack(spacing: 2) {
            Image(systemName: face.symbol).font(.system(size: spot.diameter * (big ? 0.30 : 0.40), weight: .semibold))
            if big { Text(face.title).font(.system(size: 11, weight: .bold)).textCase(.uppercase).kerning(0.6) }
        }
        .foregroundStyle(on ? .black : .white)
        .shadow(color: .black.opacity(on ? 0 : 0.8), radius: 1.5)  // legible over a bright picture
        .frame(width: spot.diameter, height: spot.diameter)
        .background(Circle().fill(on ? .white.opacity(0.85) : .black.opacity(0.5)).strokeBorder(.white.opacity(0.4), lineWidth: 1.5))
        .position(spot.center)
        .opacity(settings.touchOpacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(face.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { input.onPause() }
        .accessibilityHidden(place != .selection || control != .pause)  // the only one the app's menus lack
    }
}

@MainActor @Observable
final class TouchState {
    /// What each place sends, fixed when it is touched: its meaning may change under the finger.
    var pressed: [PlayLayout.Control: PadButtons] = [:]
    var stick = CGSize.zero  // -1...1, y down
    var stickBase: CGPoint?
    var stickHeld = false
    /// The stick is over its edge. With the original controls it must point forward, the only way the game runs.
    var runs = false
    @ObservationIgnored weak var input: InputHub?

    func letGo() {
        pressed = [:]
        stick = .zero
        stickBase = nil
        stickHeld = false
        runs = false
        send()
    }
    func send() {
        var all = pressed.values.reduce(into: directions) { $0.formUnion($1) }
        if runs { all.insert(.dash) }
        // Close to its middle a stick means nothing yet.
        input?.hold(all, stick: directions.isEmpty ? .zero : stick, from: .touch)
    }
    var directions: PadButtons { Runtime.directions(x: Float(stick.width), y: Float(-stick.height)) }
}

/// Follows every finger on its own, which SwiftUI's gestures do not.
private struct TouchPad: UIViewRepresentable {
    let layout: PlayLayout
    let place: PlayLayout.Place
    let state: TouchState
    let input: InputHub
    let haptics: Bool, modern: Bool

    func makeUIView(context: Context) -> PadView { PadView(state: state) }
    func updateUIView(_ view: PadView, context: Context) {
        state.input = input
        view.haptics = haptics
        view.modern = modern
        if view.layout != layout { view.layout = layout }
        if view.place != place { view.place = place }
    }

    final class PadView: UIView {
        var layout: PlayLayout? { didSet { reset() } }
        var haptics = true, modern = false
        var place = PlayLayout.Place.selection { didSet { placeChanged() } }
        /// `nil` in the app's own menus.
        private var situation: GameSituation? { if case .game(let now) = place { now } else { nil } }

        private enum Role {
            case stick(CGPoint)
            /// `rolled`: the thumb lies on the main button as well.
            case button(PlayLayout.Control, PadButtons, since: TimeInterval, rolled: Bool)
        }
        private let state: TouchState
        private var fingers: [UITouch: Role] = [:]
        private var aimStays = false
        /// Items or Map, asked for with the weapon raised. The game ignores them until it is down.
        private var asked: (control: PlayLayout.Control, button: PadButtons, at: TimeInterval)?, opens = false
        private let tick = UIImpactFeedbackGenerator(style: .light)

        init(state: TouchState) {
            self.state = state
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            isAccessibilityElement = true
            accessibilityLabel = String(localized: "Game controls: stick on the left, buttons on the right")
            accessibilityTraits = .allowsDirectInteraction
        }
        required init?(coder: NSCoder) { fatalError() }

        private func reset() {
            fingers = [:]
            aimStays = false
            asked = nil
            opens = false
            state.letGo()
        }
        private func placeChanged() {
            if situation == .menus || situation == nil {
                // Nobody expects the weapon to come up again after a look at the inventory.
                aimStays = false
                asked = nil
                opens = false
            } else if situation == .walking, let asked, !opens {
                // Not much later, or the menu would open out of the blue.
                guard ProcessInfo.processInfo.systemUptime - asked.at < 1.5 else { return self.asked = nil }
                opens = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.asked = nil
                    self?.opens = false
                    self?.refresh()
                }
            }
            refresh()
        }
        /// Works out from the fingers what is held.
        private func refresh() {
            var pressed: [PlayLayout.Control: PadButtons] = aimStays ? [.aim: .aim] : [:]
            for case .button(let control, let buttons, _, let rolled) in fingers.values {
                pressed[control] = buttons
                if rolled { pressed[.main] = .action }
            }
            if opens, let asked { pressed[asked.control] = asked.button }
            if pressed != state.pressed { state.pressed = pressed }
            state.send()
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let layout else { return }
            for touch in touches {
                let p = touch.location(in: self)
                if let (control, face) = button(at: p, layout) {
                    if haptics { tick.impactOccurred() }
                    if control == .pause { reset(); state.input?.onPause(); return }
                    if aimStays, control == .aim {
                        aimStays = false  // a second tap lowers the weapon that a first tap raised
                    } else if aimStays, situation != .walking, control == .status || control == .map {
                        aimStays = false
                        asked = (control, face.button, touch.timestamp)
                    } else {
                        fingers[touch] = .button(control, face.button, since: touch.timestamp, rolled: false)
                    }
                } else if layout.stickArea.contains(p), !state.stickHeld {
                    // Near the drawn stick it stays put; elsewhere it comes to the finger.
                    let home = layout.stick, base = home.distance(p) < 1.24 ? home.center : p, range = layout.stickRange
                    fingers[touch] = .stick(base)
                    state.stickBase = CGPoint(x: min(max(base.x, range.minX), range.maxX), y: min(max(base.y, range.minY), range.maxY))
                    state.stickHeld = true
                    moveStick(p, base, layout)
                }
            }
            refresh()
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let layout else { return }
            for touch in touches {
                let p = touch.location(in: self)
                switch fingers[touch] {
                case .stick(let base): moveStick(p, base, layout)
                case .button(let control, let buttons, let since, let was) where control == .aim || control == .second:
                    // Raise and fire, or run and open the door, with the same thumb.
                    let rolled = layout.spots[.main]!.distance(p) < (was ? 1.2 : 1)
                    if rolled != was {
                        if rolled, haptics { tick.impactOccurred() }
                        fingers[touch] = .button(control, buttons, since: since, rolled: rolled)
                    }
                default: break
                }
            }
            refresh()
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: true) }

        private func lift(_ touches: Set<UITouch>, cancelled: Bool) {
            for touch in touches {
                switch fingers.removeValue(forKey: touch) {
                case .stick:
                    state.stick = .zero
                    state.stickBase = nil
                    state.stickHeld = false
                    state.runs = false
                case .button(.aim, _, let since, _):
                    // A short tap keeps the weapon raised, freeing the thumb to fire.
                    if !cancelled, touch.timestamp - since < 0.25, situation != .menus { aimStays = true }
                default: break
                }
            }
            refresh()
        }
        private func moveStick(_ p: CGPoint, _ base: CGPoint, _ layout: PlayLayout) {
            let reach = layout.stick.diameter * 0.36
            var x = (p.x - base.x) / reach, y = (p.y - base.y) / reach
            let length = hypot(x, y)
            if length > 1 { x /= length; y /= length }
            state.stick = CGSize(width: x, height: y)
            // Up to the edge walks, over it runs. Going back takes a little more, so it does not flicker.
            let runs = length > (state.runs ? 1.05 : 1.2) && (modern || state.directions.contains(.up)) && situation == .walking
            if runs != state.runs {
                state.runs = runs
                if runs, haptics { tick.impactOccurred(intensity: 0.6) }
            }
        }
        private func button(at p: CGPoint, _ layout: PlayLayout) -> (PlayLayout.Control, PlayLayout.Face)? {
            layout.spots
                .compactMap { control, spot in control.face(place).map { (control, $0, spot.distance(p)) } }
                .filter { $0.2 < 1.25 }.min { $0.2 < $1.2 }.map { ($0.0, $0.1) }
        }
    }
}
