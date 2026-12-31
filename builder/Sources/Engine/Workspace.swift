import CryptoKit
import Foundation

/// The folder in which everything is made. It keeps the converted game, so that the next
/// build, for example to renew the app on an iPhone, needs neither the installer nor much time.
struct Workspace {
    let folder: URL
    /// The project's own files travel inside this app.
    private let project = Bundle.main.resourceURL!.appending(path: "Project")

    static let standard = Workspace(folder: UserDefaults.standard.string(forKey: "workspace").map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? URL.applicationSupportDirectory.appending(path: "RE2Metal Builder", directoryHint: .isDirectory))

    /// What the tools wrote when a build last failed.
    var report: URL { folder.appending(path: "report.txt") }
    var installer: URL { folder.appending(path: "Installer", directoryHint: .isDirectory) }
    var art: URL { folder.appending(path: "GameData/Launcher", directoryHint: .isDirectory) }
    var macApp: URL { folder.appending(path: "build/RE2Metal.app", directoryHint: .isDirectory) }
    var phoneApp: URL { folder.appending(path: "build/xcode-iphone/Build/Products/Release-iphoneos/RE2Metal.app", directoryHint: .isDirectory) }

    // MARK: The converted game

    /// Written when a conversion is complete. `converter` tells which version of the converter did it.
    struct Conversion: Codable, Equatable { var date: Date, converter: String }

    private var record: URL { folder.appending(path: "conversion.json") }
    var conversion: Conversion? {
        guard let data = try? Data(contentsOf: record), exists("GameData/LeonU.exe"), exists("generated/leon/leon_module.c") else { return nil }
        return try? JSONDecoder().decode(Conversion.self, from: data)
    }
    func markConverted() throws {
        try JSONEncoder().encode(Conversion(date: .now, converter: converterVersion)).write(to: record)
    }
    func markUnfinished() { try? FileManager.default.removeItem(at: record) }

    var converterVersion: String {
        var hash = SHA256()
        for part in ["config", "tools"] {
            let files = FileManager.default.enumerator(at: project.appending(path: part), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
            for file in files.sorted(by: { $0.path < $1.path }) where ["py", "json", "txt"].contains(file.pathExtension) {
                hash.update(data: (try? Data(contentsOf: file)) ?? Data())
            }
        }
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: path).path(percentEncoded: false)) }

    // MARK: Files

    /// Brings the project's files up to date and leaves alone what was made from the game.
    func update() async throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        removeLeftovers()
        for part in try files.contentsOfDirectory(atPath: project.path(percentEncoded: false)) {
            // Without a slash at the end: rsync would then put the contents of the folder in the wrong place.
            try await Tool.run(["/usr/bin/rsync", "-a", "--delete", "--exclude=*.xcodeproj", "--exclude=Generated", "--exclude=__pycache__",
                                project.path(percentEncoded: false) + "/" + part, folder.path(percentEncoded: false)])
        }
    }

    /// What a conversion that was stopped had unpacked so far.
    func removeLeftovers() {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent.hasPrefix(".convert-") { try? FileManager.default.removeItem(at: item) }
    }

    /// The space all of it takes, or nothing when there is nothing.
    var size: Int64 {
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        return (all?.lazy.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize } }.reduce(0) { $0 + Int64($1) }) ?? 0
    }
    func delete() throws { try FileManager.default.removeItem(at: folder) }
}
