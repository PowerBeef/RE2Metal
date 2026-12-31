import Foundation

/// The player's own copy, as it was dropped on the window: the two files of GOG's
/// installer, or the folder of an installed copy.
struct GameSource: Equatable {
    private(set) var installer: URL?
    private(set) var data: URL?
    private(set) var installed: URL?

    var isComplete: Bool { installed != nil || installer != nil && data != nil }
    var isEmpty: Bool { installed == nil && installer == nil && data == nil }

    struct Refusal: Error { let reason: String }

    /// Takes what is useful from the dropped files. GOG's two files may come one at a time or
    /// together; when they lie side by side, one is enough to find the other.
    mutating func add(_ dropped: [URL]) throws(Refusal) {
        var refusal: String?, found = false
        for url in dropped {
            if url.hasDirectoryPath {
                guard let inside = Self.lookInside(url) else { refusal = "There is no copy of Resident Evil 2 in “\(url.lastPathComponent)”."; continue }
                self = inside
                found = true
                continue
            }
            let name = url.lastPathComponent.lowercased()
            switch url.pathExtension.lowercased() {
            case "download", "crdownload", "part", "partial":
                refusal = "“\(url.lastPathComponent)” is still downloading. Try again when it is complete."
            case "exe" where Self.isOtherGame(name):
                refusal = "This installs a different game. Choose GOG’s installer for Resident Evil 2."
            case "exe" where name == "leonu.exe" || name == "claireu.exe":
                self = GameSource(installed: url.deletingLastPathComponent())
                found = true
            case "exe":
                (installer, installed) = (url, nil)
                data = Self.partner(of: url, ending: "bin") ?? data
                found = true
            case "bin" where Self.isOtherGame(name):
                refusal = "This belongs to a different game. Choose GOG’s files for Resident Evil 2."
            case "bin":
                (data, installed) = (url, nil)
                installer = Self.partner(of: url, ending: "exe") ?? installer
                found = true
            default:
                refusal = "“\(url.lastPathComponent)” is not part of GOG’s installer. Look for one file ending in .exe and one in .bin."
            }
        }
        if !found, let refusal { throw Refusal(reason: refusal) }
    }

    init() {}
    private init(installed: URL) { self.installed = installed }

    /// setup_resident_evil_2_… is right, setup_resident_evil_3_… is not; anything without a name we know gets a chance.
    private static func isOtherGame(_ name: String) -> Bool {
        name.hasPrefix("setup_") && !name.hasPrefix("setup_resident_evil_2")
    }

    private static func partner(of url: URL, ending: String) -> URL? {
        let stem = url.deletingPathExtension().lastPathComponent
        let name = ending == "bin" ? stem + "-1.bin" : (stem.hasSuffix("-1") ? String(stem.dropLast(2)) : stem) + ".exe"
        let other = url.deletingLastPathComponent().appending(path: name)
        return FileManager.default.fileExists(atPath: other.path(percentEncoded: false)) ? other : nil
    }

    private static func lookInside(_ folder: URL) -> GameSource? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if files.contains(where: { $0.lastPathComponent.lowercased() == "leonu.exe" }) { return GameSource(installed: folder) }
        var source = GameSource()
        for file in files where file.lastPathComponent.lowercased().hasPrefix("setup_resident_evil_2") { try? source.add([file]) }
        return source.isEmpty ? nil : source
    }

    /// What to give the converter. The installer's two files are linked side by side under matching
    /// names, wherever they are and whatever the browser called them.
    func prepare(in folder: URL) throws -> URL {
        if let installed { return installed }
        guard let installer, let data else { throw Refusal(reason: "One of the two installer files is missing.") }
        let files = FileManager.default
        try? files.removeItem(at: folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appending(path: "setup_resident_evil_2.exe")
        try files.createSymbolicLink(at: link, withDestinationURL: installer)
        try files.createSymbolicLink(at: folder.appending(path: "setup_resident_evil_2-1.bin"), withDestinationURL: data)
        return link
    }

    static func size(of url: URL?) -> String? {
        guard let bytes = url.flatMap({ try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }) else { return nil }
        return Int64(bytes).formatted(.byteCount(style: .file))
    }
}
