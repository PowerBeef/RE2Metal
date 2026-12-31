import AppKit
import Observation

/// Everything the window shows and does.
@MainActor @Observable
final class Builder {
    enum Stage { case gathering, working, finished, failed }

    private(set) var stage = Stage.gathering
    let workspace = Workspace.standard

    // MARK: The player's copy

    private(set) var source = GameSource()
    /// Why the last dropped file was refused.
    private(set) var refusal: String?
    private(set) var conversion: Workspace.Conversion?
    /// The player wants to use another copy although one is converted already.
    private(set) var replacesCopy = false

    var hasGame: Bool { source.isComplete || conversion != nil && !replacesCopy }

    func add(_ files: [URL]) {
        guard stage != .working, !files.isEmpty else { return }
        if stage != .gathering { startOver() }
        do throws(GameSource.Refusal) {
            try source.add(files)
            refusal = nil
            if conversion != nil { replacesCopy = true }
        } catch { refusal = error.reason }
    }
    func clearCopy() { source = GameSource(); refusal = nil }
    func replaceCopy() { clearCopy(); replacesCopy = true }
    func keepCopy() { clearCopy(); replacesCopy = false }

    // MARK: Where to

    var forMac = UserDefaults.standard.object(forKey: "forMac") == nil || UserDefaults.standard.bool(forKey: "forMac") { didSet { UserDefaults.standard.set(forMac, forKey: "forMac") } }
    var forPhone = UserDefaults.standard.bool(forKey: "forPhone") { didSet { UserDefaults.standard.set(forPhone, forKey: "forPhone") } }
    var applications = URL(filePath: UserDefaults.standard.string(forKey: "applications") ?? "/Applications", directoryHint: .isDirectory) {
        didSet { UserDefaults.standard.set(applications.path(percentEncoded: false), forKey: "applications") }
    }
    private(set) var phones: [Phone] = []
    private(set) var teams: [Team] = []
    private(set) var hasLookedForPhones = false
    var phoneID = UserDefaults.standard.string(forKey: "phone") { didSet { UserDefaults.standard.set(phoneID, forKey: "phone") } }
    var teamID = UserDefaults.standard.string(forKey: "team") { didSet { UserDefaults.standard.set(teamID, forKey: "team") } }
    /// Empty for the one made from the team.
    var customAppID = UserDefaults.standard.string(forKey: "appID") ?? "" { didSet { UserDefaults.standard.set(customAppID, forKey: "appID") } }

    var phone: Phone? { phones.first { $0.id == phoneID } ?? phones.first }
    var team: Team? { teams.first { $0.id == teamID } ?? teams.first }
    var appID: String { customAppID.isEmpty ? team?.appID ?? "" : customAppID }

    // MARK: What this Mac lacks

    var needs: [Need] { missing + (forPhone ? phoneSupport.map { [$0] } ?? [] : []) }
    private var missing: [Need] = []
    /// Xcode's support for iOS. Only a build that fails for it shows that it is missing.
    private var phoneSupport: Need?
    private(set) var isChecking = true
    /// The one being installed at the moment, and the last line its installer wrote.
    private(set) var fixing: Need.ID?
    private(set) var fixingLine = ""
    private(set) var fixingFailed: Need.ID?

    /// Why it cannot start yet, or nothing.
    var obstacle: String? {
        if !hasGame { return source.installer != nil ? "The .bin file is missing" : source.data != nil ? "The .exe file is missing" : "Waiting for your copy" }
        if !needs.isEmpty { return needs.count == 1 ? "One thing is missing" : "\(needs.count) things are missing" }
        if !forMac && !forPhone { return "Choose where to install it" }
        if forPhone {
            guard let phone else { return hasLookedForPhones ? "No iPhone or iPad found" : "Looking for your device" }
            if phone.obstacle != nil { return "\(phone.isPad ? "The iPad" : "The iPhone") is not ready" }
            if team == nil { return "Add your Apple account to Xcode" }
        }
        return isChecking ? "Checking this Mac" : nil
    }

    func check() async {
        guard stage != .working, fixing == nil else { return }
        conversion = workspace.conversion
        teams = Team.all()
        let missing = await Needs.missing(converted: conversion != nil && !replacesCopy, workspace: workspace.folder)
        // The tools of a cancelled task are stopped, which would look as if they were missing.
        guard !Task.isCancelled else { return }
        self.missing = missing
        isChecking = false
    }
    func lookForPhones() async {
        guard forPhone, stage == .gathering else { return }
        let found = await Phone.all()
        if found != phones { phones = found }
        hasLookedForPhones = true
    }

    func fix(_ need: Need) {
        guard let fix = need.fix, fixing == nil else { return }
        fixingFailed = nil
        switch fix {
        case .open(let url): NSWorkspace.shared.open(url)
        case .run(let command):
            (fixing, fixingLine) = (need.id, "Starting…")
            Task {
                do {
                    for try await line in Tool.lines(command, environment: Needs.environment) {
                        fixingLine = line.replacing(/^\s*(==> |Error: )?/, with: "", maxReplacements: 1)
                    }
                    if need == phoneSupport { phoneSupport = nil }
                } catch { fixingFailed = need.id }
                fixing = nil
                await check()
            }
        }
    }

    // MARK: The work

    private(set) var steps: [Step] = []
    private(set) var progress = 0.0
    private(set) var trouble: Trouble?
    private(set) var phoneExpiry: Date?
    private var work: Task<Void, Never>?
    private var stepStart = Date.now

    var currentStep: Step? { steps.first { $0.state == .running } }

    func start() {
        guard stage != .working, obstacle == nil else { return }
        if forMac, let game = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.re2metal").first {
            let question = NSAlert()
            question.messageText = "RE2Metal is open"
            question.informativeText = "It has to quit before the new version can be installed. What you did since your last save in the game is lost."
            question.addButton(withTitle: "Quit RE2Metal")
            question.addButton(withTitle: "Cancel")
            guard question.runModal() == .alertFirstButtonReturn else { return }
            game.terminate()
        }
        let converts = source.isComplete, updates = !converts && conversion?.converter != workspace.converterVersion
        var kinds: [Step.Kind] = converts ? [.unpack, .copy, .movies, .art, .translate] : updates ? [.art, .translate] : []
        if converts, source.installed != nil { kinds.removeFirst() }
        if forMac { kinds += [.buildMac, .installMac] }
        if forPhone { kinds += [.buildPhone, .installPhone] }
        steps = kinds.map { Step(kind: $0) }
        (progress, trouble, phoneExpiry, stage) = (0, nil, nil, .working)
        try? FileManager.default.removeItem(at: workspace.report)

        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Building RE2Metal")
        work = Task {
            let clock = Task { while !Task.isCancelled { advance(); try? await Task.sleep(for: .milliseconds(100)) } }
            do {
                await Tool.settle()
                begin(steps[0].kind)
                try await workspace.update()
                if converts { try await convert() } else if updates { try await translate() }
                if forMac { try await buildForMac() }
                if forPhone { try await buildForPhone() }
                for i in steps.indices { steps[i].state = .done }
                progress = 1
                stage = .finished
                NSApp.requestUserAttention(.informationalRequest)
            } catch is CancellationError {
                stage = .gathering
            } catch where Task.isCancelled {
                stage = .gathering
            } catch let failure as Tool.Failure {
                fail(Trouble(step: currentStep?.kind ?? .unpack, output: failure.output))
            } catch let refusal as GameSource.Refusal {
                fail(Trouble("The installer is not complete", refusal.reason))
            } catch {
                fail(Trouble("That did not work", error.localizedDescription))
            }
            clock.cancel()
            ProcessInfo.processInfo.endActivity(awake)
            Task {  // not in this one, which may be cancelled
                await Tool.settle()
                if stage != .working { workspace.removeLeftovers() }
                await check()
            }
        }
    }
    func stop() { work?.cancel() }
    private func fail(_ trouble: Trouble) {
        self.trouble = trouble
        try? trouble.log.write(to: workspace.report, atomically: true, encoding: .utf8)
        stage = .failed
        NSApp.requestUserAttention(.informationalRequest)
    }

    /// Back to the first screen, where the copy that was just converted is ready for more.
    func startOver() {
        if stage == .finished || trouble?.isAboutTheCopy == true { keepCopy() }
        trouble = nil
        stage = .gathering
        steps = []
        progress = 0
        Task { await check() }
    }
    func fixTrouble() {
        guard let need = trouble?.need else { return }
        startOver()
        if case .run = need.fix { phoneSupport = need }
        fix(need)
    }

    // MARK: Steps

    private func begin(_ kind: Step.Kind) {
        guard let index = steps.firstIndex(where: { $0.kind == kind }), steps[index].state != .running else { return }
        for i in 0..<index { steps[i].state = .done }
        steps[index].state = .running
        stepStart = .now
    }
    private func note(_ text: String, _ kind: Step.Kind) {
        if let i = steps.firstIndex(where: { $0.kind == kind }) { steps[i].note = text }
    }
    private func reach(_ fraction: Double, _ kind: Step.Kind) {
        if let i = steps.firstIndex(where: { $0.kind == kind }) { steps[i].fraction = max(steps[i].fraction, min(1, fraction)) }
    }

    /// Moves the whole forward: by what the tools report, and in between by the time a step usually takes.
    private func advance() {
        let total = steps.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return }
        let sum = steps.reduce(0.0) { sum, step in
            switch step.state {
            case .waiting: sum
            case .done: sum + step.seconds
            case .running: sum + step.seconds * max(step.fraction, 0.95 * (1 - exp(-1.2 * Date.now.timeIntervalSince(stepStart) / step.seconds)) * (step.fraction > 0 ? 0 : 1))
            }
        }
        progress = max(progress, sum / total)
    }

    private func convert() async throws {
        let file = try source.prepare(in: workspace.installer)
        // The Python that comes with Xcode; others may lack parts.
        try await follow(["/usr/bin/python3", "-u", "tools/convert.py", file.path(percentEncoded: false)])
        try workspace.markConverted()
        try? FileManager.default.removeItem(at: workspace.installer)
        conversion = workspace.conversion
        keepCopy()  // should the build fail, the next try starts from here
    }
    /// This app came with a newer converter than the one that prepared the game.
    private func translate() async throws {
        workspace.markUnfinished()
        try await follow(["/usr/bin/python3", "-u", "tools/convert.py", "--only-art"])
        try await follow(["/usr/bin/python3", "-u", "tools/convert.py", "--only-code"])
        try workspace.markConverted()
    }
    private func follow(_ command: [String]) async throws {
        var functions = 0
        for try await line in Tool.lines(command, in: workspace.folder, environment: Needs.environment) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("==> Copying") {
                // Until here the copy was only looked at, and a game that was prepared before is still whole.
                workspace.markUnfinished()
                conversion = nil
                begin(.copy)
            }
            else if line.hasPrefix("==> Converting") { begin(.movies) }
            else if line.hasPrefix("==> Preparing") { begin(.art) }
            else if line.hasPrefix("==> Translating") { begin(.translate) }
            else if line.contains(": GOG ") { note(line.components(separatedBy: ": ").last ?? "", .unpack) }
            else if let match = line.wholeMatch(of: /(\d+) of (\d+) movies/), let done = Double(match.1), let all = Double(match.2) {
                reach(done / all, .movies)
                note("\(match.1) of \(match.2)", .movies)
            } else if let match = line.firstMatch(of: /: (\d+) functions/), let count = Int(match.1) {
                functions += count
                note("\(functions.formatted()) functions", .translate)
            }
        }
        try Task.checkCancellation()
    }

    private func buildForMac() async throws {
        begin(.buildMac)
        try await build(["tools/build.sh", "mac"], log: "build/mac.log", as: .buildMac)
        begin(.installMac)
        try await installOnMac()
        note(applications.lastPathComponent, .installMac)
    }
    private func buildForPhone() async throws {
        guard let phone, let team else { return }
        begin(.buildPhone)
        try await build(["tools/build.sh", "iphone", phone.id], log: "build/iphone.log", as: .buildPhone, environment: ["TEAM": team.id, "APP_ID": appID])
        phoneExpiry = Provisioning.expiry(of: workspace.phoneApp)
        note(phone.name, .installPhone)
    }

    /// Xcode's log grows by a line for every file it compiles.
    private func build(_ command: [String], log: String, as kind: Step.Kind, environment: [String: String] = [:]) async throws {
        let file = workspace.folder.appending(path: log)
        try? FileManager.default.removeItem(at: file)
        let watch = Task {
            while !Task.isCancelled {
                let compiled = await Task.detached { (try? String(contentsOf: file, encoding: .utf8))?.components(separatedBy: "\nCompileC ").count ?? 1 }.value - 1
                if compiled > 0 { reach(Double(compiled) / 118, kind) }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        defer { watch.cancel() }
        for try await line in Tool.lines(["/bin/bash"] + command, in: workspace.folder, environment: Needs.environment.merging(environment) { $1 }) {
            if line.hasPrefix("==> Installing") { begin(.installPhone) }
        }
        try Task.checkCancellation()
    }

    private func installOnMac() async throws {
        let app = workspace.macApp, target = applications.appending(path: "RE2Metal.app"), new = applications.appending(path: ".RE2Metal-new.app")
        for _ in 0..<50 where !NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.re2metal").isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.detached {
            let files = FileManager.default
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if files.fileExists(atPath: target.path(percentEncoded: false)), Bundle(url: target)?.bundleIdentifier != Bundle(url: app)?.bundleIdentifier {
                throw GameSource.Refusal(reason: "There is a different app named RE2Metal in \(target.deletingLastPathComponent().lastPathComponent). Move it away first.")
            }
            try? files.removeItem(at: new)
            try files.copyItem(at: app, to: new)
            if files.fileExists(atPath: target.path(percentEncoded: false)) { _ = try files.replaceItemAt(target, withItemAt: new) } else { try files.moveItem(at: new, to: target) }
        }.value
    }

    // MARK: Afterwards

    var installedApp: URL { applications.appending(path: "RE2Metal.app") }
    func play() { NSWorkspace.shared.openApplication(at: installedApp, configuration: .init()) }
    func reveal() { NSWorkspace.shared.activateFileViewerSelecting([installedApp]) }

    func deleteWorkspace() {
        guard stage != .working else { return }
        let size = workspace.size
        let question = NSAlert()
        question.messageText = "Delete the prepared game?"
        question.informativeText = "This frees \(size.formatted(.byteCount(style: .file))). Installed apps, your saves and GOG’s installer stay. To build again you need the installer once more."
        question.addButton(withTitle: "Delete").hasDestructiveAction = true
        question.addButton(withTitle: "Cancel")
        guard question.runModal() == .alertFirstButtonReturn else { return }
        do { try workspace.delete() } catch { NSAlert(error: error).runModal() }
        startOver()
        replacesCopy = false
    }
}
