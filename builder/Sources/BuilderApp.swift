import SwiftUI

// The question this window answers: is everything here, and is my game ready?
// The metaphor: the quiet room of a survival horror game, where a typewriter keeps your
// progress. Two inventory slots take the player's files, a heartbeat shows the condition
// of this Mac, and the night outside turns to morning as the work goes on.
// The temperature: tense, but safe. All of it is drawn for this app; nothing is from the game.
@main
struct BuilderApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var builder: Builder { delegate.builder }

    var body: some Scene {
        Window("RE2Metal Builder", id: "builder") {
            RootView(builder: builder)
                .frame(minWidth: 1080, minHeight: 660)
                .preferredColorScheme(.dark)  // it is night
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 700)
        .windowBackgroundDragBehavior(.enabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Installer…") { choose() }.keyboardShortcut("o").disabled(builder.stage != .gathering)
                Divider()
                Button("Show Working Folder in Finder") { NSWorkspace.shared.open(builder.workspace.folder) }
                    .disabled(!FileManager.default.fileExists(atPath: builder.workspace.folder.path(percentEncoded: false)))
                Button("Delete Prepared Game…") { builder.deleteWorkspace() }.disabled(builder.conversion == nil || builder.stage == .working)
            }
            CommandGroup(replacing: .help) {
                Link("RE2Metal on GitHub", destination: URL(string: "https://github.com/PowerBeef/RE2Metal")!)
            }
        }
    }

    private func choose() { FilePanel.chooseInstaller { builder.add($0) } }
}

enum FilePanel {
    @MainActor static func chooseInstaller(_ use: ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.message = "Choose both files of GOG’s installer, or the folder of an installed copy."
        panel.prompt = "Use"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { use(panel.urls) }
    }
    @MainActor static func chooseFolder(_ use: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.message = "Choose where to install RE2Metal."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { use(url) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let builder = Builder()

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    /// Files dropped on the icon in the Dock.
    func application(_ app: NSApplication, open urls: [URL]) { builder.add(urls) }
    func applicationDidBecomeActive(_ notification: Notification) { Task { await builder.check() } }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard builder.stage == .working else { return .terminateNow }
        let question = NSAlert()
        question.messageText = "Stop building?"
        question.informativeText = "RE2Metal is not finished yet."
        question.addButton(withTitle: "Stop and Quit")
        question.addButton(withTitle: "Keep Building")
        return question.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { Tool.stopAll() }
}
