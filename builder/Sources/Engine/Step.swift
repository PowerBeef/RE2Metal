import Foundation

/// One line of the report: something that has to happen between the installer and the finished app.
struct Step: Identifiable, Equatable {
    enum Kind: CaseIterable { case unpack, copy, movies, art, translate, buildMac, installMac, buildPhone, installPhone }
    enum State: Equatable { case waiting, running, done }

    let kind: Kind
    var state = State.waiting
    /// How far it is, where the tools say so.
    var fraction = 0.0
    /// What there is to tell about it, for example how many movies.
    var note: String?
    var id: Kind { kind }

    var title: String {
        let (before, during, after) = switch kind {
        case .unpack: ("Unpack the installer", "Unpacking the installer", "Unpacked the installer")
        case .copy: ("Copy the game’s files", "Copying the game’s files", "Copied the game’s files")
        case .movies: ("Convert the movies", "Converting the movies", "Converted the movies")
        case .art: ("Take out the menu pictures", "Taking out the menu pictures", "Took out the menu pictures")
        case .translate: ("Translate both programs", "Translating both programs", "Translated both programs")
        case .buildMac: ("Build the Mac app", "Building the Mac app", "Built the Mac app")
        case .installMac: ("Install it on this Mac", "Installing it on this Mac", "Installed it on this Mac")
        case .buildPhone: ("Build the iPhone app", "Building the iPhone app", "Built the iPhone app")
        case .installPhone: ("Install it on the device", "Installing it on the device", "Installed it on the device")
        }
        return switch state { case .waiting: before; case .running: during; case .done: after }
    }

    /// Seconds it takes on an M-series Mac. Only the proportions matter: they decide
    /// how much of the whole each step is, and how fast one moves that reports nothing.
    var seconds: Double {
        switch kind {
        case .unpack: 7
        case .copy, .art, .installMac: 1
        case .movies: 31
        case .translate: 6
        case .buildMac: 14
        case .buildPhone: 20
        case .installPhone: 15
        }
    }
}

/// Why it did not work, in words that help.
struct Trouble: Equatable {
    var title: String, advice: String
    /// What would help, if this app can do something about it.
    var need: Need?
    var button: String? { need?.button == "Install" ? "Install \(need!.title)" : need?.button }
    /// Only another copy of the game can help.
    var isAboutTheCopy = false
    var log = ""

    init(_ title: String, _ advice: String, need: Need? = nil, isAboutTheCopy: Bool = false) {
        (self.title, self.advice, self.need, self.isAboutTheCopy) = (title, advice, need, isAboutTheCopy)
    }

    /// Explains what the tools wrote.
    init(step: Step.Kind, output: [String]) {
        let log = output.joined(separator: "\n"), text = log.lowercased()
        func has(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }
        self = if has("is not the supported release", "not found in") {
            Trouble("This is another release", "RE2Metal is made for GOG’s release 1.0 hotfix5 of Resident Evil 2. Download the current offline installer from your GOG library.", isAboutTheCopy: true)
        } else if has("innoextract failed") {
            Trouble("The installer could not be unpacked", "One of the two files may be incomplete. Download both again from your GOG library.", isAboutTheCopy: true)
        } else if has("no space left") {
            Trouble("The disk is full", "Free about 4 GB, then try again.")
        } else if has("could not find a version", "connection", "pip", "ssl") && step == .unpack {
            Trouble("No internet connection", "The first conversion needs a small library from the internet. Check the connection and try again.")
        } else if has("no account for team", "no accounts", "account credentials", "session has expired") {
            Trouble("Xcode needs your Apple account", "Sign in under Xcode › Settings › Apple Accounts, then try again.",
                    need: Need(id: "account", title: "Apple account", detail: "", button: "Open Xcode", fix: .open(Needs.xcode)))
        } else if has("maximum number of apps", "maximum app id", "app id limit") {
            Trouble("This Apple account has reached its limit", "A free account can have three apps on a device. Delete one that you installed from Xcode, then try again.")
        } else if has("cannot be registered to your development team", "is not available") && has("bundle identifier") {
            Trouble("The app identifier is taken", "Choose another one under iPhone or iPad › App Identifier.")
        } else if has("is not installed. please download", "platform is not installed", "not installed. to use with xcode") {
            Trouble("Xcode cannot build for iPhone yet", "Its support for iOS is a separate download.",
                    need: Need(id: "ios", title: "iOS Support", detail: "Xcode needs it to build for iPhone. A large download.", button: "Install", fix: .run(["xcodebuild", "-downloadPlatform", "iOS"])))
        } else if has("developer mode") {
            Trouble("Developer Mode is off", "On the device, turn it on in Settings › Privacy & Security › Developer Mode. The device restarts once.")
        } else if has("locked") && step == .installPhone {
            Trouble("The device is locked", "Unlock it and keep it unlocked, then try again.")
        } else if has("unable to find a destination", "device is not connected", "not available", "timed out", "coredeviceerror") && [.buildPhone, .installPhone].contains(step) {
            Trouble("The device cannot be reached", "Connect it with a cable, unlock it, and tap Trust if it asks.")
        } else {
            Trouble("That did not work", output.last { $0.hasPrefix("error: ") }.map { String($0.dropFirst(7)).capitalizedSentence } ?? "The report has the details.")
        }
        self.log = log
    }
}

private extension String {
    var capitalizedSentence: String { prefix(1).uppercased() + dropFirst() + (hasSuffix(".") ? "" : ".") }
}
