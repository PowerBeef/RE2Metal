import Foundation

/// An iPhone or iPad that this Mac knows.
struct Phone: Identifiable, Equatable {
    let id: String, name: String, model: String
    /// What stands in the way of installing on it.
    let obstacle: String?
    var isPad: Bool { model.hasPrefix("iPad") }

    static func all() async -> [Phone] {
        let file = FileManager.default.temporaryDirectory.appending(path: "devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try? await Tool.run(["xcrun", "devicectl", "list", "devices", "--timeout", "5", "--json-output", file.path(percentEncoded: false)], environment: Needs.environment)
        guard let data = try? Data(contentsOf: file), let list = try? JSONDecoder().decode(List.self, from: data) else { return [] }
        return list.result.devices.compactMap(Phone.init).sorted { ($0.obstacle == nil ? 0 : 1, $0.name) < ($1.obstacle == nil ? 0 : 1, $1.name) }
    }

    private init?(_ device: List.Device) {
        guard device.hardwareProperties.reality != "simulated", let udid = device.hardwareProperties.udid,
              ["iOS", "iPadOS"].contains(device.hardwareProperties.platform) else { return nil }
        id = udid
        model = device.hardwareProperties.marketingName ?? "iPhone"
        name = device.deviceProperties.name ?? model
        // iPhone13,1 and iPad13,1 are the first with an A14 chip, which Metal 4 needs.
        let generation = device.hardwareProperties.productType?.split(separator: ",").first.flatMap { Int($0.filter(\.isNumber)) } ?? 99
        let system = device.deviceProperties.osVersionNumber.flatMap { Int($0.split(separator: ".").first ?? "") } ?? 99
        obstacle = if generation < 13 { "Needs an A14 chip or later." }
            else if system < 27 { "Needs iOS 27." }
            else if device.connectionProperties.pairingState != "paired" { "Unlock it and tap Trust." }
            else if device.connectionProperties.tunnelState == "unavailable" { "Not connected. Plug it in or unlock it." }
            else if device.deviceProperties.developerModeStatus == "disabled" { "Turn on Developer Mode in Settings › Privacy & Security." }
            else { nil }
    }

    private struct List: Decodable {
        struct Device: Decodable {
            struct Connection: Decodable { var pairingState: String?, tunnelState: String? }
            struct Properties: Decodable { var name: String?, developerModeStatus: String?, osVersionNumber: String? }
            struct Hardware: Decodable { var udid: String?, marketingName: String?, platform: String?, productType: String?, reality: String? }
            var connectionProperties: Connection, deviceProperties: Properties, hardwareProperties: Hardware
        }
        struct Result: Decodable { var devices: [Device] }
        var result: Result
    }
}

/// Someone who may sign apps: an Apple account that was added to Xcode.
struct Team: Identifiable, Hashable {
    let id: String, name: String
    /// Apps signed with a free account stop after seven days.
    let isFree: Bool

    static func all() -> [Team] {
        CFPreferencesAppSynchronize("com.apple.dt.Xcode" as CFString)
        let accounts = CFPreferencesCopyAppValue("IDEProvisioningTeamByIdentifier" as CFString, "com.apple.dt.Xcode" as CFString) as? [String: [[String: Any]]] ?? [:]
        var seen: Set<String> = []
        return accounts.values.joined().compactMap { team in
            guard let id = team["teamID"] as? String, seen.insert(id).inserted else { return nil }
            return Team(id: id, name: team["teamName"] as? String ?? id, isFree: team["isFreeProvisioningTeam"] as? Bool ?? false)
        }.sorted { $0.name < $1.name }
    }

    /// Bundle identifiers are unique in the world, so everyone signs with their own.
    var appID: String { "io.github.re2metal.\(id.lowercased())" }
}

enum Provisioning {
    /// When the app that was just built stops working, from the profile inside it.
    static func expiry(of app: URL) -> Date? {
        guard let data = try? Data(contentsOf: app.appending(path: "embedded.mobileprovision")),
              let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8)),
              let profile = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any] else { return nil }
        return profile["ExpirationDate"] as? Date
    }
}
