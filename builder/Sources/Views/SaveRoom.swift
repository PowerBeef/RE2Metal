import SwiftUI

/// The room behind everything. `morning` runs from 0, a rainy night, to 1.
struct SaveRoom: View {
    let morning: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var isActive

    /// The size in which the positions below are given.
    private static let picture = CGSize(width: 1344, height: 756)

    var body: some View {
        GeometryReader { space in
            let scale = max(space.size.width / Self.picture.width, space.size.height / Self.picture.height)
            let size = CGSize(width: Self.picture.width * scale, height: Self.picture.height * scale)
            ZStack {
                Image(.night).resizable().interpolation(.high)
                Image(.dawn).resizable().interpolation(.high).opacity(morning)
                moving(Self.lamp, scale, drawLamp)
                moving(Self.glass, scale, drawRain)
            }
            .frame(width: size.width, height: size.height)
            .frame(width: space.size.width, height: space.size.height, alignment: .leading)
            // Darker towards the edges and behind the panels.
            .overlay { LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.35)], startPoint: .leading, endPoint: .trailing) }
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let lamp = CGRect(x: 133, y: 205, width: 480, height: 400)
    private static let glass = CGRect(x: 570, y: 55, width: 202, height: 455)

    /// Only these two parts of the picture are drawn again and again, and not while another app is in front.
    private func moving(_ part: CGRect, _ scale: CGFloat, _ draw: @escaping (GraphicsContext, Double) -> Void) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !isActive || morning >= 1)) { time in
            Canvas { context, _ in
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -part.minX, y: -part.minY)
                draw(context, time.date.timeIntervalSinceReferenceDate)
            }
        }
        .frame(width: part.width * scale, height: part.height * scale)
        .position(x: part.midX * scale, y: part.midY * scale)
    }

    /// The old wiring makes the lamp breathe a little.
    private func drawLamp(_ context: GraphicsContext, _ time: Double) {
        let flicker = 0.75 + 0.12 * sin(time * 2.1) + 0.08 * sin(time * 7.3) * sin(time * 0.7)
        var glow = context
        glow.blendMode = .plusLighter
        glow.opacity = max(0, 1 - morning * 1.6) * flicker
        glow.fill(Path(ellipseIn: Self.lamp),
                  with: .radialGradient(Gradient(colors: [Color(red: 0.55, green: 0.40, blue: 0.14).opacity(0.42), .clear]), center: CGPoint(x: 373, y: 405), startRadius: 4, endRadius: 200))
    }

    private static let pane: Path = {
        var path = Path()
        path.addRect(CGRect(x: 570, y: 165, width: 202, height: 345))
        path.addEllipse(in: CGRect(x: 570, y: 55, width: 202, height: 220))
        return path
    }()

    /// Rain on the glass, which stops as morning comes.
    private func drawRain(_ context: GraphicsContext, _ time: Double) {
        let amount = max(0, 1 - morning * 1.4)
        guard amount > 0 else { return }
        var rain = context
        rain.clip(to: Self.pane)
        var seed: UInt64 = 98
        func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double((seed >> 33) % 1000) / 1000 }
        for _ in 0..<46 {
            let x = 570 + 202 * random(), speed = 190 + 260 * random(), length = 14 + 26 * random(), start = random() * 600, strength = 0.10 + 0.22 * random()
            let y = 30 + (start + time * speed).truncatingRemainder(dividingBy: 520)
            var drop = Path()
            drop.move(to: CGPoint(x: x, y: y))
            drop.addLine(to: CGPoint(x: x - length * 0.06, y: y + length))
            rain.stroke(drop, with: .color(Color(red: 0.75, green: 0.86, blue: 1).opacity(strength * amount)), lineWidth: 0.8)
        }
    }
}
