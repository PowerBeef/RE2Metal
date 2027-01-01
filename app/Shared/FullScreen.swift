#if os(macOS)
import AppKit

/// Keeps the game's window and the player's choice in step. There is one choice for the switch
/// in the options, the View menu and the green button, and the next start follows it too.
@MainActor
final class FullScreen {
    private let settings: GameSettings
    private weak var window: NSWindow?
    /// During the animation the window ignores requests; the choice is looked at again afterwards.
    /// It has a limit, because nothing is announced when macOS gives up in the middle.
    private var movesUntil = ContinuousClock.now
    /// Whether the player started the animation at the window itself, with the green button.
    private var isTheirs = false

    init(settings: GameSettings) { self.settings = settings }

    func manage(_ window: NSWindow) {
        guard window !== self.window else { return }
        self.window = window
        observe(NSWindow.willEnterFullScreenNotification) { $0.begin(true) }
        observe(NSWindow.willExitFullScreenNotification) { $0.begin(false) }
        observe(NSWindow.didEnterFullScreenNotification) { $0.end(true) }
        observe(NSWindow.didExitFullScreenNotification) { $0.end(false) }
        // A window cannot enter full screen before it is on the screen.
        observe(NSWindow.didChangeOcclusionStateNotification) { $0.apply() }
        // Nor can it change while the options lie over it.
        observe(NSWindow.didEndSheetNotification) { $0.apply() }
    }

    func apply() {
        guard let window, ContinuousClock.now >= movesUntil, window.attachedSheet == nil, window.occlusionState.contains(.visible),
              window.styleMask.contains(.fullScreen) != settings.fullScreen else { return }
        window.toggleFullScreen(nil)
    }

    private func begin(_ full: Bool) {
        movesUntil = .now + .seconds(3)
        isTheirs = settings.fullScreen != full
    }

    private func end(_ full: Bool) {
        movesUntil = .now
        // A window that is closed leaves full screen as well, which says nothing about the next start.
        if isTheirs, window?.isVisible == true { settings.fullScreen = full } else { apply() }
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (FullScreen) -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
    }
}
#endif
