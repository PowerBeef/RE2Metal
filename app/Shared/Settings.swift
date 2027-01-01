import Foundation
import Observation

/// The player's preferences, saved as they change and applied to a running game at once.
@MainActor @Observable
final class GameSettings {
    enum Detail: Int, CaseIterable, Identifiable {
        case display = 0, double = 4, original = 2
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .display: "Match the display"
            case .double: "1280 × 960"
            case .original: "640 × 480, as in 1999"
            }
        }
    }

    var detail: Detail { didSet { save(detail.rawValue, "detail") } }
    var smoothTextures: Bool { didSet { save(smoothTextures, "smoothTextures") } }
    var fillsScreen: Bool { didSet { save(fillsScreen, "fillsScreen") } }
    #if os(macOS)
    var fullScreen: Bool { didSet { save(fullScreen, "fullScreen") } }
    #endif
    var brightness: Double { didSet { save(brightness, "brightness") } }
    var volume: Double { didSet { save(volume, "volume") } }
    var modernControls: Bool { didSet { save(modernControls, "modernControls") } }
    var touchOpacity: Double { didSet { save(touchOpacity, "touchOpacity") } }
    var haptics: Bool { didSet { save(haptics, "haptics") } }
    var lastGame: Game { didSet { save(lastGame.rawValue, "lastGame") } }

    @ObservationIgnored var onChange: () -> Void = {}

    init() {
        let d = UserDefaults.standard
        d.register(defaults: ["fullScreen": true, "smoothTextures": true, "brightness": 1.0, "volume": 1.0, "modernControls": true, "touchOpacity": 0.7, "haptics": true])
        detail = Detail(rawValue: d.integer(forKey: "detail")) ?? .display
        smoothTextures = d.bool(forKey: "smoothTextures")
        fillsScreen = d.bool(forKey: "fillsScreen")
        #if os(macOS)
        fullScreen = d.bool(forKey: "fullScreen")
        #endif
        brightness = d.double(forKey: "brightness")
        volume = d.double(forKey: "volume")
        modernControls = d.bool(forKey: "modernControls")
        touchOpacity = d.double(forKey: "touchOpacity")
        haptics = d.bool(forKey: "haptics")
        lastGame = Game(rawValue: d.integer(forKey: "lastGame")) ?? .leon
        apply()
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        apply()
        onChange()
    }
    private func apply() {
        Runtime.apply(EngineOptions(scale: Int32(detail.rawValue), smooth: ObjCBool(smoothTextures), stretch: ObjCBool(fillsScreen),
                                    brightness: Float(brightness), volume: Float(volume)))
        Runtime.setModernControls(modernControls)
    }
}
