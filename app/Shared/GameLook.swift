import ImageIO
import SwiftUI

/// Shows a menu exactly where and how the game shows its own screens: laid out on
/// 320 x 240 dots, drawn on a canvas a whole number of times that size, and fitted to
/// the place of the game's picture as one image, with the player's picture options.
struct GameScreen<Content: View>: View {
    /// The game's picture, and the height of the surface it is drawn on.
    let picture: CGRect, output: CGFloat
    @ViewBuilder let content: (_ dot: CGFloat) -> Content
    @Environment(GameSession.self) private var session
    @Environment(\.displayScale) private var displayScale

    /// The largest 4:3 rectangle in the middle, as in renderer.mm, or all of it.
    nonisolated static func picture(in size: CGSize, fills: Bool, scale: CGFloat) -> CGRect {
        if fills { return CGRect(origin: .zero, size: size) }
        var w = size.width * scale, h = size.height * scale
        if w / h > 4 / 3 { w = (h * 4 / 3).rounded() } else { h = (w * 3 / 4).rounded() }
        return CGRect(x: ((size.width * scale - w) / 2).rounded(.down) / scale, y: ((size.height * scale - h) / 2).rounded(.down) / scale,
                      width: w / scale, height: h / scale)
    }

    var body: some View {
        let chosen = session.settings.detail.rawValue
        let dot = CGFloat(chosen > 0 ? chosen : min(9, max(2, Int((output * displayScale / 240).rounded(.up))))) / displayScale
        content(dot)
            .frame(width: 320 * dot, height: 240 * dot)
            .drawingGroup()
            .colorEffect(ShaderLibrary.menu_brightness(.float(session.settings.brightness)), isEnabled: session.settings.brightness != 1)
            .scaleEffect(x: picture.width / (320 * dot), y: picture.height / (240 * dot), anchor: .topLeading)
            .frame(width: picture.width, height: picture.height, alignment: .topLeading)
            .offset(x: picture.minX, y: picture.minY)
    }
}

/// Parts of the game's own PLAYER SELECT screen, for the menus around the game.
/// The pictures come out of the user's copy (tools/art.py). Positions below are in
/// SELECT_W.TIM.
@MainActor
struct GameLook {
    static let shared = GameLook(folder: GameSession.data.appending(path: "Launcher"))

    let leon, claire: CGImage
    private let frame, items: CGImage
    /// The top and the bottom of the original screen, 320 dots wide.
    private let titleBar, controlPanel: CGImage
    /// Steel with bevelled edges: a low bar, and a panel. Both stretch.
    private let bar, panel: CGImage
    private let glyphs: [CGImage]

    init?(folder: URL) {
        func load(_ name: String) -> CGImage? {
            guard let source = CGImageSourceCreateWithURL(folder.appending(path: name + ".png") as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let leon = load("leon"), let claire = load("claire"), let frame = load("frame"), let items = load("items") else { return nil }
        (self.leon, self.claire, self.frame, self.items) = (leon, claire, frame, items)
        // The original cut its plates into pieces to fit them into one texture.
        titleBar = Self.join(frame, width: 320, height: 24, [(0, 120, 256, 24, 0, 0), (0, 144, 64, 24, 256, 0)])
        let plate = Self.join(frame, width: 320, height: 80, [(0, 176, 256, 80, 0, 0), (64, 144, 64, 24, 256, 0), (128, 144, 64, 24, 256, 24), (192, 144, 64, 32, 256, 48)])
        // Drawn in two parts that overlap, for a taller first line; the last rows are off screen.
        controlPanel = Self.join(plate, width: 320, height: 81, [(0, 0, 320, 10, 0, 0), (0, 7, 320, 71, 0, 10)])
        bar = Self.join(frame, width: 66, height: 22, [(0, 122, 58, 22, 0, 0), (56, 146, 8, 22, 58, 0)])
        panel = Self.join(frame, width: 24, height: 80, [(0, 176, 11, 80, 0, 0), (175, 176, 3, 80, 11, 0), (118, 144, 10, 24, 14, 0), (182, 144, 10, 24, 14, 24), (246, 144, 10, 32, 14, 48)])
        glyphs = (0..<96).map { frame.cropping(to: CGRect(x: $0 % 32 * 8, y: $0 / 32 * 10, width: 8, height: 10))! }
    }

    private static func join(_ source: CGImage, width: Int, height: Int, _ parts: [(Int, Int, Int, Int, Int, Int)]) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (x, y, w, h, toX, toY) in parts {
            context.draw(source.cropping(to: CGRect(x: x, y: y, width: w, height: h))!, in: CGRect(x: toX, y: height - toY - h, width: w, height: h))
        }
        return context.makeImage()!
    }

    /// A piece of the texture, one of its dots being `dot` points wide.
    func piece(_ x: Int, _ y: Int, _ width: Int, _ height: Int, dot: CGFloat) -> Image {
        Image(decorative: frame.cropping(to: CGRect(x: x, y: y, width: width, height: height))!, scale: 1 / dot).interpolation(.none)
    }
    func title(dot: CGFloat) -> Image { Image(decorative: titleBar, scale: 1 / dot).interpolation(.none) }
    func bottom(dot: CGFloat) -> Image { Image(decorative: controlPanel, scale: 1 / dot).interpolation(.none) }
    func steelBar(dot: CGFloat) -> some View {
        Image(decorative: bar, scale: 1 / dot).interpolation(.none).resizable(capInsets: .init(top: 5 * dot, leading: 8 * dot, bottom: 5 * dot, trailing: 8 * dot))
    }
    func steelPanel(dot: CGFloat) -> some View {
        Image(decorative: panel, scale: 1 / dot).interpolation(.none).resizable(capInsets: .init(top: 6 * dot, leading: 11 * dot, bottom: 6 * dot, trailing: 10 * dot))
    }
    /// The green text box with its separate first line.
    func textBox(dot: CGFloat) -> some View {
        piece(11, 181, 164, 71, dot: dot)
            .resizable(capInsets: .init(top: 14 * dot, leading: 34 * dot, bottom: 4 * dot, trailing: 34 * dot))
    }
    /// Something to carry, by the game's number for it; nothing is number 0.
    func item(_ number: Int, dot: CGFloat) -> Image {
        let n = (0..<96).contains(number) ? number : 0
        return Image(decorative: items.cropping(to: CGRect(x: n % 6 * 40, y: n / 6 * 30, width: 40, height: 30))!, scale: 1 / dot).interpolation(.none)
    }
    static let cursor: Character = "\\"  // the texture has a block in its place
    func glyph(_ character: Character) -> CGImage? {
        guard let code = character.asciiValue, code > 32, code < 128 else { return nil }
        return glyphs[Int(code) - 32]
    }
}

/// Text in the game's typewriter face, appearing letter by letter as it does there.
struct TypedText: View {
    let lines: [String]
    let dot: CGFloat
    var since: Date = .distantPast
    var showsCursor = true
    var still = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { timeline in
            Canvas { context, _ in
                guard let look = GameLook.shared else { return }
                let elapsed = still ? .infinity : timeline.date.timeIntervalSince(since)
                var left = elapsed > 60 ? .max : max(0, Int(elapsed * 45)), end = CGPoint.zero
                for (row, line) in lines.enumerated() where left > 0 {
                    for (column, character) in line.prefix(left).enumerated() {
                        end = CGPoint(x: CGFloat(column + 1) * 8 * dot, y: CGFloat(row) * 10 * dot)
                        draw(look.glyph(character), &context, end.x - 8 * dot, end.y)
                    }
                    left -= min(left, line.count)
                }
                if showsCursor, still || Int(timeline.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 {
                    draw(look.glyph(GameLook.cursor), &context, end.x, end.y)
                }
            }
        }
        .frame(width: CGFloat((lines.map(\.count).max() ?? 0) + 1) * 8 * dot, height: CGFloat(lines.count) * 10 * dot)
        .accessibilityElement()
        .accessibilityLabel(lines.filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func draw(_ glyph: CGImage?, _ context: inout GraphicsContext, _ x: CGFloat, _ y: CGFloat) {
        guard let glyph else { return }
        context.draw(Image(decorative: glyph, scale: 1).interpolation(.none), in: CGRect(x: x, y: y, width: 8 * dot, height: 10 * dot))
    }
}

/// A steel key with its sign pressed into it.
struct SteelKey: ButtonStyle {
    let dot: CGFloat
    var lit = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity).frame(height: 22 * dot)
            .background { if let look = GameLook.shared { look.steelBar(dot: dot) } else { Color.gray } }
            .brightness(configuration.isPressed ? -0.12 : hovered || lit ? 0.07 : 0)
            .offset(y: configuration.isPressed ? dot : 0)
            .contentShape(.rect.inset(by: -4))
            .onHover { hovered = $0 }
    }
}

/// A word on a steel key, in the kind of letter the game uses on its plates.
struct KeyLabel: View {
    let text: LocalizedStringKey
    let dot: CGFloat
    var body: some View {
        Text(text).textCase(.uppercase).font(.custom("Copperplate-Bold", fixedSize: 15 * dot)).engraved(dot: dot).lineLimit(1)
    }
}

extension View {
    /// Dark green with a light lower edge, like the lettering of the original.
    func engraved(dot: CGFloat) -> some View {
        foregroundStyle(Color(red: 0.04, green: 0.24, blue: 0.05)).shadow(color: Color(red: 0.72, green: 0.80, blue: 0.72), radius: 0, x: dot * 0.8, y: dot * 0.8)
    }
}
