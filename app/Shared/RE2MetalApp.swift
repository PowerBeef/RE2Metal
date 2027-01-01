import SwiftUI

@main
struct RE2MetalApp: App {
    @State private var session = GameSession()
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("RE2Metal", id: "game") {
            RootView().environment(session).frame(minWidth: 640, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultWindowPlacement { _, context in
            // As large as the screen allows in the shape of the game's picture.
            let room = context.defaultDisplay.visibleRect.size, height = min(960, room.height, room.width * 3 / 4)
            return WindowPlacement(size: CGSize(width: (height * 4 / 3).rounded(), height: height))
        }
        .commands { GameCommands(session: session) }
        Settings {
            OptionsForm(settings: session.settings, input: session.input).frame(width: 460).fixedSize(horizontal: false, vertical: true)
        }
        #else
        WindowGroup {
            RootView().environment(session)
        }
        .onChange(of: scenePhase) { _, phase in session.appBecame(phase) }
        #endif
    }
}

#if os(macOS)
struct GameCommands: Commands {
    let session: GameSession

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Play Leon’s Story") { session.start(.leon) }.keyboardShortcut("1").disabled(session.running != nil)
            Button("Play Claire’s Story") { session.start(.claire) }.keyboardShortcut("2").disabled(session.running != nil)
            Divider()
            Button(session.isPaused ? "Resume" : "Pause") { session.togglePause() }.keyboardShortcut("p").disabled(session.running == nil)
            Button("End Game") { session.endGame() }.disabled(session.running == nil)
            Divider()
            Button("Show Saved Games in Finder") { session.revealSaves() }
        }
        CommandGroup(after: .toolbar) {
            Button(session.settings.fullScreen ? "Exit Full Screen" : "Enter Full Screen") { session.settings.fullScreen.toggle() }
                .keyboardShortcut("f", modifiers: [.control, .command])
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // AppKit adds "Enter Full Screen" to the View menu on some starts and not on others. The app has its own.
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    // The game thread never returns by itself, and a normal exit would tear down
    // memory it is still using. Everything worth keeping is on disk already.
    func applicationWillTerminate(_ notification: Notification) {
        Runtime.setPaused(true)
        Runtime.setSuspended(true)
        UserDefaults.standard.synchronize()
        _exit(0)
    }
}
#endif
