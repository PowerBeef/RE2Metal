import SwiftUI

extension Game {
    var name: String { self == .leon ? "Leon" : "Claire" }
    /// As the game's own PLAYER SELECT screen writes it.
    var fullName: String { self == .leon ? "Leon S.Kennedy" : "Claire Redfield" }
    var introduction: [String] { self == .leon ? ["R.P.D. officer,", "first day on duty."] : ["Looking for her", "brother Chris."] }
    /// Pistol, knife, and the one thing only this person carries. The game's numbers.
    var firstItems: [Int] { self == .leon ? [2, 1, 47] : [3, 1, 48] }
}

/// A saved game, described by the file name the game gives it: "Claire A_01_Hall".
struct SavedGame: Identifiable, Equatable {
    let id: String
    let game: Game
    let story: String
    let place: String
    let date: Date
    /// What is carried, by the game's numbers, the personal item last.
    let items: [Int]

    init?(file: URL) {
        let parts = file.deletingPathExtension().lastPathComponent.split(separator: "_", maxSplits: 2)
        guard file.pathExtension.uppercased() == "RESIDENT2", parts.count == 3 else { return nil }
        id = file.lastPathComponent
        game = parts[0].hasPrefix("Claire") ? .claire : .leon
        story = parts[0].split(separator: " ").last.map(String.init) ?? "A"
        place = String(parts[2])
        date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        // Eleven slots of four bytes: what, how many, and which half of a two-slot weapon.
        let bag = ((try? Data(contentsOf: file)) ?? Data()).dropFirst(0x598).prefix(44)
        items = stride(from: bag.startIndex, to: bag.endIndex, by: 4).compactMap { at in
            bag.endIndex - at >= 4 && bag[at] != 0 && bag[at + 2] != 2 ? Int(bag[at]) : nil
        }
    }

    /// Date and time in letters the game's typeface has.
    var stamp: String {
        date.formatted(Date.VerbatimFormatStyle(format: "\(month: .abbreviated) \(day: .defaultDigits), \(year: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                                locale: Locale(identifier: "en_US"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }
}

/// Owns the running game and everything around it.
@MainActor @Observable
final class GameSession {
    private(set) var running: Game?
    private(set) var isPaused = false
    private(set) var problem: String?
    private(set) var saves: [SavedGame] = []
    /// Highlighted on the start screen.
    var choice: Game { didSet { settings.lastGame = choice } }
    var showsOptions = false

    let settings = GameSettings()
    let input = InputHub()
    let surface = SurfaceView()
    @ObservationIgnored private var pausedByItself = false
    @ObservationIgnored private var hasBeenActive = false
    @ObservationIgnored private var awake: NSObjectProtocol?
    #if os(macOS)
    @ObservationIgnored private lazy var fullScreen = FullScreen(settings: settings)
    #endif

    static let data = Bundle.main.resourceURL!.appending(path: "GameData")
    #if os(macOS)
    static let savesFolder = URL.applicationSupportDirectory.appending(path: "RE2Metal/Saves")
    #else
    static let savesFolder = URL.documentsDirectory.appending(path: "Saves")
    #endif

    init() {
        choice = settings.lastGame
        if !Runtime.prepare(layer: surface.metalLayer) {
            problem = "RE2Metal needs a graphics chip with Metal 4: an Apple silicon Mac, or an iPhone with A14 Bionic or later."
        } else if !FileManager.default.fileExists(atPath: Self.data.appending(path: "LeonU.exe").path) {
            problem = "This copy was built without the game. Convert your own copy with tools/convert.py, then build again."
        }
        input.onPause = { [weak self] in
            guard let self else { return }
            if running == nil { showsOptions.toggle() } else { togglePause() }
        }
        settings.onChange = { [weak self] in self?.settingsChanged() }
        applyVibration()
        refreshSaves()
        #if os(macOS)
        surface.onWindow = { [weak self] in self?.fullScreen.manage($0) }
        surface.onFullScreen = { [weak self] in self?.settings.fullScreen.toggle() }
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pauseByItself() }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.pausedByItself == true { self?.resume() } }
        }
        #endif
        // `-play leon` starts a game directly.
        switch UserDefaults.standard.string(forKey: "play") {
        case "leon": start(.leon)
        case "claire": start(.claire)
        default: break
        }
    }

    private func settingsChanged() {
        applyVibration()
        #if os(macOS)
        fullScreen.apply()
        #endif
    }
    private func applyVibration() { input.rumble.isOn = settings.haptics }

    // MARK: Playing

    func start(_ game: Game) {
        guard running == nil, problem == nil else { return }
        choice = game
        running = game
        isPaused = false
        input.situation = .menus
        input.isPlaying = true
        keepAwake(true)
        Runtime.run(game, data: Self.data, saves: Self.savesFolder) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
    }

    private func ended() {
        running = nil
        isPaused = false
        showsOptions = false
        input.isPlaying = false
        keepAwake(false)
        refreshSaves()
    }

    func togglePause() { isPaused ? resume() : pause() }

    func pause() {
        guard running != nil, !isPaused else { return }
        isPaused = true
        input.isPlaying = false
        Runtime.setPaused(true)
        keepAwake(false)
    }

    func resume() {
        guard running != nil, isPaused else { return }
        pausedByItself = false
        isPaused = false
        showsOptions = false
        input.isPlaying = true
        Runtime.setPaused(false)
        keepAwake(true)
    }

    func endGame() {
        guard running != nil else { return }
        resume()
        Runtime.quit()
    }

    private func pauseByItself() {
        guard running != nil, !isPaused else { return }
        pause()
        pausedByItself = true
    }

    #if os(iOS)
    func appBecame(_ phase: ScenePhase) {
        // While launching, the app is not active yet: that is no reason to pause.
        if phase == .active { hasBeenActive = true } else if hasBeenActive { pauseByItself() }
        Runtime.setSuspended(phase == .background)
        if phase == .active { refreshSaves() }
    }
    #endif

    // MARK: Saved games

    func refreshSaves() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.savesFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        saves = files.compactMap(SavedGame.init).sorted { $0.date > $1.date }
    }

    #if os(macOS)
    func revealSaves() {
        try? FileManager.default.createDirectory(at: Self.savesFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([Self.savesFolder])
    }
    #endif

    private func keepAwake(_ on: Bool) {
        #if os(macOS)
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = on ? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical], reason: "Playing") : nil
        #else
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }
}
