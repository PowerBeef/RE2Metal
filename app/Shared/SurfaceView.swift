import QuartzCore
import SwiftUI

/// The view the game draws into. One exists for the whole life of the app, because
/// the renderer keeps its Metal layer.
#if os(macOS)
final class SurfaceView: NSView {
    let metalLayer = CAMetalLayer()
    weak var input: InputHub?
    var onWindow: (NSWindow) -> Void = { _ in }
    var onFullScreen: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // While the window is being resized the last picture is scaled to fit.
        layerContentsPlacement = .scaleProportionallyToFit
        layerContentsRedrawPolicy = .never
    }
    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer { metalLayer }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidMoveToWindow() {
        guard let window else { return }
        window.backgroundColor = .black
        window.isMovableByWindowBackground = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.makeFirstResponder(self)
        updateSize()
        onWindow(window)
    }
    override func layout() { super.layout(); updateSize() }
    override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); updateSize() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateSize() }

    private func updateSize() {
        guard let window, !inLiveResize else { return }
        metalLayer.contentsScale = window.backingScaleFactor
        Runtime.resize(to: convertToBacking(bounds).size)
    }

    // MARK: Keyboard and mouse

    override func keyDown(with event: NSEvent) {
        NSCursor.setHiddenUntilMouseMoves(true)
        if event.isARepeat { return }
        // Globe-F, as everywhere on the Mac. The menu can only show one shortcut and has Control-Command-F.
        if event.modifierFlags.contains(.function), event.charactersIgnoringModifiers?.lowercased() == "f" { return onFullScreen() }
        if !handle(event, down: true) { super.keyDown(with: event) }
    }
    override func keyUp(with event: NSEvent) { if !handle(event, down: false) { super.keyUp(with: event) } }
    override func flagsChanged(with event: NSEvent) {
        _ = input?.keyboard("shift", down: event.modifierFlags.contains(.shift))
        _ = input?.keyboard("option", down: event.modifierFlags.contains(.option))
    }
    private func handle(_ event: NSEvent, down: Bool) -> Bool {
        let name: String
        switch event.keyCode {
        case 126: name = "up"
        case 125: name = "down"
        case 123: name = "left"
        case 124: name = "right"
        case 36, 76: name = "return"
        case 49: name = "space"
        case 48: name = "tab"
        case 53: name = "escape"
        // By position, so that W A S D stay together on every keyboard layout.
        case 13: name = "w"
        case 0: name = "a"
        case 1: name = "s"
        case 2: name = "d"
        default: name = event.charactersIgnoringModifiers?.lowercased() ?? ""
        }
        return input?.keyboard(name, down: down) ?? false
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); input?.mouse(.action, down: true) }
    override func mouseUp(with event: NSEvent) { input?.mouse(.action, down: false) }
    override func rightMouseDown(with event: NSEvent) { input?.mouse(.aim, down: true) }
    override func rightMouseUp(with event: NSEvent) { input?.mouse(.aim, down: false) }
}

struct GameSurface: NSViewRepresentable {
    let session: GameSession
    func makeNSView(context: Context) -> SurfaceView {
        session.surface.input = session.input
        return session.surface
    }
    func updateNSView(_ view: SurfaceView, context: Context) {}
}
#else
final class SurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundColor = .black
        let scale = window?.windowScene?.screen.nativeScale ?? traitCollection.displayScale
        metalLayer.contentsScale = scale
        Runtime.resize(to: CGSize(width: bounds.width * scale, height: bounds.height * scale))
    }
}

struct GameSurface: UIViewRepresentable {
    let session: GameSession
    func makeUIView(context: Context) -> SurfaceView { session.surface }
    func updateUIView(_ view: SurfaceView, context: Context) {}
}
#endif
