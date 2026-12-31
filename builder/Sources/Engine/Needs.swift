import AppKit

/// Something this Mac lacks before it can build, and the way to get it.
struct Need: Identifiable, Equatable {
    enum Fix: Equatable {
        case open(URL)
        case run([String])
    }
    let id: String, title: String, detail: String
    var button: String?, fix: Fix?
}

enum Needs {
    static let homebrewTools = ["innoextract", "ffmpeg", "xcodegen"]

    /// Everything that is missing, in the order in which it is best dealt with.
    static func missing(converted: Bool, workspace: URL) async -> [Need] {
        async let xcode = missingFromXcode()
        async let tools = tools(converted ? ["xcodegen"] : homebrewTools)
        return await xcode + tools + space(workspace, converted ? 2 : 4)
    }

    /// The Xcode to use. The one chosen with xcode-select may be only the command line tools.
    static let developerFolder: String? = {
        let selected = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
        if selected.contains(".app/") { return selected }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode")?.appending(path: "Contents/Developer").path(percentEncoded: false)
    }()
    static var xcode: URL { URL(filePath: developerFolder ?? "/Applications/Xcode.app/Contents/Developer").deletingLastPathComponent().deletingLastPathComponent() }
    static var environment: [String: String] { developerFolder.map { ["DEVELOPER_DIR": $0] } ?? [:] }

    private static func missingFromXcode() async -> [Need] {
        let store = Need.Fix.open(URL(string: "macappstore://apps.apple.com/app/xcode/id497799835")!)
        guard developerFolder != nil else {
            return [Need(id: "xcode", title: "Xcode", detail: "Apple’s free tool that builds the apps. A large download.", button: "Get Xcode", fix: store)]
        }
        let version = Bundle(url: xcode)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        guard version.compare("27", options: .numeric) != .orderedAscending else {
            return [Need(id: "xcode", title: "Xcode 27", detail: "This Mac has version \(version).", button: "Update", fix: store)]
        }
        guard (try? await Tool.run(["xcodebuild", "-checkFirstLaunchStatus"], environment: environment)) != nil,
              (try? await Tool.run(["xcodebuild", "-license", "check"], environment: environment)) != nil else {
            return [Need(id: "first launch", title: "Finish setting up Xcode", detail: "Open it once and accept what it asks.", button: "Open Xcode", fix: .open(xcode))]
        }
        guard (try? await Tool.run(["xcrun", "metal", "--version"], environment: environment)) != nil else {
            return [Need(id: "metal", title: "Metal Toolchain", detail: "The part of Xcode that builds the graphics.", button: "Install",
                         fix: .run(["xcodebuild", "-downloadComponent", "MetalToolchain"]))]
        }
        return []
    }

    private static func tools(_ wanted: [String]) async -> [Need] {
        let missing = wanted.filter { Tool.find($0) == nil }
        if missing.isEmpty { return [] }
        let names = missing.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        guard Tool.find("brew") != nil else {
            return [Need(id: "homebrew", title: "Homebrew", detail: "Installs \(names) for you.", button: "Get Homebrew", fix: .open(URL(string: "https://brew.sh")!))]
        }
        return [Need(id: "tools", title: missing.count == 1 ? "One small tool" : "\(missing.count) small tools", detail: names, button: "Install", fix: .run(["brew", "install"] + missing))]
    }

    private static func space(_ workspace: URL, _ gigabytes: Int64) -> [Need] {
        let folder = workspace.deletingLastPathComponent()
        guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
              free < gigabytes * 1_000_000_000 else { return [] }
        return [Need(id: "space", title: "\(gigabytes) GB of free space", detail: "There is \(free.formatted(.byteCount(style: .file))) now.")]
    }
}
