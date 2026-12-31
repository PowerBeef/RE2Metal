import GameController
import SwiftUI

/// The game, with whatever belongs in front of it.
struct RootView: View {
    @Environment(GameSession.self) private var session
    #if os(macOS)
    @Environment(\.displayScale) private var displayScale
    #endif

    var body: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            let full = CGSize(width: geometry.size.width + safe.leading + safe.trailing, height: geometry.size.height + safe.top + safe.bottom)
            ZStack(alignment: .topLeading) {
                Color.black
                #if os(macOS)
                let picture = GameScreen<EmptyView>.picture(in: full, fills: session.settings.fillsScreen, scale: displayScale), output = full.height
                GameSurface(session: session)
                #else
                let layout = PlayLayout(size: full, safe: safe, showsControls: !session.input.usesController, fills: session.settings.fillsScreen)
                let picture = layout.picture, output = picture.height
                GameSurface(session: session)
                    .handlesGameControllerEvents(matching: .gamepad)
                    .frame(width: layout.picture.width, height: layout.picture.height)
                    .offset(x: layout.picture.minX, y: layout.picture.minY)
                #endif
                if session.running == nil {
                    LauncherView(picture: picture, output: output).transition(.opacity)
                }
                if session.isPaused {
                    PauseView(picture: picture, output: output).transition(.opacity)
                }
                #if os(iOS)
                // The same controls for choosing a character and for the pause menu as for playing.
                if session.problem == nil {
                    if session.input.usesController {
                        Color.clear.contentShape(.rect).onTapGesture { session.input.usesController = false }
                            .accessibilityLabel("Show touch controls").accessibilityAddTraits(.isButton)
                    } else {
                        TouchControls(layout: layout, input: session.input, settings: session.settings, place: session.running == nil ? .selection : session.isPaused ? .pause : .game(session.input.situation))
                    }
                }
                #endif
            }
            .frame(width: full.width, height: full.height)
            .ignoresSafeArea()
        }
        .animation(.easeOut(duration: 0.35), value: session.running)
        .animation(.easeOut(duration: 0.2), value: session.isPaused)
        .background(.black)
        .preferredColorScheme(.dark)
        #if os(iOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        #endif
        .sheet(isPresented: Bindable(session).showsOptions) { OptionsSheet(settings: session.settings, input: session.input) }
    }
}

/// Shown over the stopped game, and operated like the game's own menus. On iPhone and iPad
/// the touch controls lie over it, so there is nothing on it to tap.
struct PauseView: View {
    private enum Item: CaseIterable { case resume, options, end }
    @Environment(GameSession.self) private var session
    let picture: CGRect, output: CGFloat
    @State private var highlighted = Item.resume
    @State private var pointer: CGPoint?

    var body: some View {
        GameScreen(picture: picture, output: output) { dot in
            VStack(spacing: 5 * dot) {
                TypedText(lines: ["Paused"], dot: dot, showsCursor: false, still: true)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TypedText(lines: ["Ending the game loses", "what you did since the", "last typewriter save."], dot: dot, showsCursor: false, still: true)
                    .accessibilityLabel("Ending the game loses what you did since the last typewriter save.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(y: -4 * dot)
            }
            .padding(.leading, 6 * dot)
            .frame(width: 200 * dot, height: 46 * dot, alignment: .top)
            .background { GameLook.shared?.textBox(dot: dot) }
            .safeAreaInset(edge: .bottom, spacing: 7 * dot) {
                VStack(spacing: 4 * dot) {
                    row(.resume, "Resume", dot)
                    row(.options, "Options", dot)
                    row(.end, "End game", dot)
                }
            }
            .fixedSize()
            .padding(.init(top: 10 * dot, leading: 13 * dot, bottom: 9 * dot, trailing: 12 * dot))
            .background { if let look = GameLook.shared { look.steelPanel(dot: dot) } else { Color.black } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.black.opacity(0.6))
        .onAppear {
            session.input.onMenu = { move in
                guard !session.showsOptions else { return }
                let all = Item.allCases, i = all.firstIndex(of: highlighted)!
                switch move {
                case .up: highlighted = all[max(i - 1, 0)]
                case .down: highlighted = all[min(i + 1, all.count - 1)]
                case .confirm: choose(highlighted)
                case .cancel: session.resume()
                default: break
                }
            }
        }
    }

    private func row(_ item: Item, _ title: LocalizedStringKey, _ dot: CGFloat) -> some View {
        let on = item == highlighted
        return Button { choose(item) } label: {
            KeyLabel(text: title, dot: dot)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) {
                    if on { GameLook.shared?.piece(240, 50, 10, 20, dot: dot).scaleEffect(0.6).padding(.leading, 6 * dot) }
                }
        }
        .buttonStyle(SteelKey(dot: dot, lit: on))
        .accessibilityLabel(Text(title))
        // Only a pointer that moves marks anything. One that happens to rest on "End game"
        // when the menu opens must not make Return end the game.
        .onContinuousHover(coordinateSpace: .global) {
            guard case .active(let point) = $0 else { return }
            if let pointer, pointer != point { highlighted = item }
            pointer = point
        }
    }

    private func choose(_ item: Item) {
        switch item {
        case .resume: session.resume()
        case .options: session.showsOptions = true
        case .end: session.endGame()
        }
    }
}
