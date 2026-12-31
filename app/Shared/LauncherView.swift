// THE QUESTION    Who do you want to play, and where did they stop?
// THE METAPHOR    The game's own PLAYER SELECT screen: same place, same size, same dots.
// THE TEMPERATURE Tense and quiet: one person in the light, the other in the dark.
// THE STAGE       The burning street and the empty one, side by side. Text and grid show
//                 the latest save: its place, its date, and what is really in the bag.
import SwiftUI

/// Everything is placed in the 320 x 240 dots of the original, so that it looks the same
/// on every screen and nothing moves when the game takes over.
///
/// It is operated like the game's own menus and with the same controls: left and right to
/// choose, the action button to begin. Nothing on it can be tapped (TouchControls lie over
/// it), and the Mac's mouse points at what a click, there the action button, then does.
struct LauncherView: View {
    let picture: CGRect, output: CGFloat
    @Environment(GameSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chosenAt = Date.now
    /// The options are marked instead of the play key.
    @State private var onOptions = false
    #if os(macOS)
    @State private var pointer = CGPoint.zero
    private let hasOptionsKey = true
    #else
    /// The touch controls bring their own.
    private var hasOptionsKey: Bool { session.input.usesController }
    #endif

    private var split: CGFloat { session.choice == .leon ? 184 : 136 }
    private var lastSave: SavedGame? { session.saves.first { $0.game == session.choice } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            if let look = GameLook.shared, session.problem == nil {
                GameScreen(picture: picture, output: output) { dot in
                    ZStack(alignment: .topLeading) {
                        stage(look, dot).offset(y: 24 * dot)
                        look.title(dot: dot)
                            .accessibilityElement().accessibilityLabel("Player select").accessibilityAddTraits(.isHeader)
                        if hasOptionsKey { optionsKey(look, dot).offset(x: 284 * dot, y: 1 * dot) }
                        look.bottom(dot: dot).offset(y: 159 * dot).accessibilityHidden(true)
                        TypedText(lines: [session.choice.fullName], dot: dot, since: chosenAt, showsCursor: false, still: reduceMotion)
                            .offset(x: 14 * dot, y: 166 * dot)
                        TypedText(lines: report, dot: dot, since: chosenAt.addingTimeInterval(0.35), still: reduceMotion)
                            .offset(x: 14 * dot, y: 178 * dot)
                        bag(look, dot).offset(x: 184 * dot, y: 176 * dot)
                    }
                    .frame(width: 320 * dot, height: 240 * dot, alignment: .topLeading)
                    .background(.black)
                }
                .allowsHitTesting(false)
                #if os(macOS)
                mouse
                #endif
            } else {
                Label(session.problem ?? "The pictures of this screen are missing. Run tools/convert.py --only-art, then build again.", systemImage: "exclamationmark.triangle.fill")
                    .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sensoryFeedback(.selection, trigger: session.choice)
        .onChange(of: session.choice) { chosenAt = .now }
        .onAppear {
            chosenAt = .now
            session.input.onMenu = { move in
                guard !session.showsOptions else { return }
                switch move {
                case .left: choose(.leon)
                case .right: choose(.claire)
                case .up: onOptions = hasOptionsKey
                case .down, .cancel: onOptions = false
                case .confirm: confirm()
                case .options: session.showsOptions = true
                }
            }
        }
        .onChange(of: hasOptionsKey) { onOptions = false }
    }

    private func choose(_ game: Game) {
        onOptions = false
        guard game != session.choice else { return }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.12)) { session.choice = game }
    }
    private func confirm() {
        if onOptions { session.showsOptions = true } else { session.start(session.choice) }
    }

    #if os(macOS)
    private var mouse: some View {
        Color.clear.contentShape(.rect)
            .onContinuousHover { if case .active(let point) = $0, point != pointer { pointer = point; mark(point) } }
            .gesture(SpatialTapGesture().onEnded { if mark($0.location) { confirm() } })
            .frame(width: picture.width, height: picture.height)
            .offset(x: picture.minX, y: picture.minY)
            .accessibilityHidden(true)
    }

    /// Marks what is under the pointer, if it is something to choose.
    @discardableResult
    private func mark(_ point: CGPoint) -> Bool {
        let x = point.x / picture.width * 320, y = point.y / picture.height * 240
        if y < 24, x > 280 { onOptions = true; return true }
        guard y >= 24, y < 159 else { return false }
        choose(x < split ? .leon : .claire)
        return true
    }
    #endif

    // MARK: The two of them

    private func stage(_ look: GameLook, _ dot: CGFloat) -> some View {
        let leon = session.choice == .leon
        return ZStack(alignment: .topLeading) {
            person(.leon, look.leon, middle: 164, top: 44, from: 0, to: split, dot)
            person(.claire, look.claire, middle: 178, top: 39, from: split, to: 320, dot)
            // The game's own arrows, towards the one in the dark.
            TimelineView(.animation(minimumInterval: 1 / 15, paused: reduceMotion)) { timeline in
                look.piece(240, leon ? 50 : 30, 10, 20, dot: dot)
                    .opacity(reduceMotion ? 0.8 : 0.55 + 0.35 * sin(timeline.date.timeIntervalSinceReferenceDate * 4))
            }
            .offset(x: (split - 5) * dot, y: 57 * dot)
            .accessibilityHidden(true)
            Button { session.start(session.choice) } label: { look.piece(70, 125, 61, 14, dot: dot) }
                .buttonStyle(SteelKey(dot: dot, lit: !onOptions))
                .frame(width: 76 * dot)
                .offset(x: ((leon ? split / 2 : (320 + split) / 2) - 38) * dot, y: 109 * dot)
                .accessibilityLabel("Play as \(session.choice.name)")
        }
        .frame(width: 320 * dot, height: 135 * dot, alignment: .topLeading)
        .clipped()
    }

    private func person(_ game: Game, _ art: CGImage, middle: CGFloat, top: CGFloat, from: CGFloat, to: CGFloat, _ dot: CGFloat) -> some View {
        let on = session.choice == game, width = CGFloat(art.width), height = CGFloat(art.height)
        let scale = 192 / width  // in dots: a little wider than the larger half
        let x = min(0, max(to - from - 192, (to - from) / 2 - middle * scale))
        return Button { choose(game) } label: {
            Image(decorative: art, scale: 1).resizable().interpolation(.high)
                .frame(width: 192 * dot, height: height * scale * dot)
                .offset(x: x * dot, y: -top * scale * dot)
                .frame(width: (to - from) * dot, height: 135 * dot, alignment: .topLeading)
                .clipped()
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16)],
                                   startPoint: game == .leon ? .trailing : .leading, endPoint: game == .leon ? .leading : .trailing)
                }
                .saturation(on ? 1 : 0.35)
                .colorMultiply(on ? .white : Color(white: 0.34))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(game.fullName)’s story")
        .accessibilityAddTraits(on ? .isSelected : [])
        .offset(x: from * dot)
    }

    private func optionsKey(_ look: GameLook, _ dot: CGFloat) -> some View {
        Button { session.showsOptions = true } label: {
            Image(systemName: "gearshape.fill").font(.system(size: 12 * dot, weight: .bold)).engraved(dot: dot)
                .frame(width: 26 * dot, height: 22 * dot)
                .overlay(alignment: .leading) {
                    if onOptions { look.piece(240, 50, 10, 20, dot: dot).scaleEffect(0.6).offset(x: -7 * dot) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Options")
    }

    // MARK: The latest save

    /// What is carried in it, or what each of them starts with. The grid takes six things as
    /// in the original, and up to twelve smaller ones when the bag is fuller.
    private func bag(_ look: GameLook, _ dot: CGFloat) -> some View {
        let carried = lastSave?.items ?? session.choice.firstItems, small = carried.count > 6
        let columns = small ? 4 : 3, width: CGFloat = 120 / CGFloat(columns), height: CGFloat = small ? 20 : 30
        return ZStack(alignment: .topLeading) {
            ForEach(Array(carried.prefix(12).enumerated()), id: \.offset) { i, number in
                look.item(number, dot: dot).resizable().interpolation(small ? .high : .none).scaledToFit()
                    .frame(width: width * dot, height: height * dot)
                    .offset(x: CGFloat(i % columns) * width * dot, y: CGFloat(i / columns) * height * dot)
            }
        }
        .accessibilityHidden(true)
    }

    private var report: [String] {
        guard let lastSave else { return session.choice.introduction + ["", "No saved games yet."] }
        let count = session.saves.count { $0.game == session.choice }
        return ["Last saved in", lastSave.place, "Scenario \(lastSave.story)", lastSave.stamp, "\(count) saved \(count == 1 ? "game" : "games")"]
    }
}
