import GameController
import SwiftUI

/// The settings in the order of the form, for whoever goes through them with a controller.
/// The last stop only brings the list of buttons into view.
enum OptionRow: CaseIterable {
    #if os(macOS)
    case fullScreen
    #endif
    case detail, smoothTextures, fillsScreen, brightness, volume, modernControls
    #if os(iOS)
    case touchOpacity
    #endif
    case haptics, buttons
}

extension GameSettings {
    static let brightnessRange = 0.6...1.6, volumeRange = 0.0...1.0, touchOpacityRange = 0.15...1.0

    /// One step to the left or to the right: a tenth of a slider, the next choice, off or on.
    func change(_ row: OptionRow, by step: Int) {
        switch row {
        #if os(macOS)
        case .fullScreen: fullScreen = step > 0
        #endif
        case .detail:
            let all = Detail.allCases, i = all.firstIndex(of: detail)! + step
            if all.indices.contains(i) { detail = all[i] }
        case .smoothTextures: smoothTextures = step > 0
        case .fillsScreen: fillsScreen = step > 0
        case .brightness: brightness = moved(brightness, by: step, in: Self.brightnessRange)
        case .volume: volume = moved(volume, by: step, in: Self.volumeRange)
        case .modernControls: modernControls = step > 0
        #if os(iOS)
        case .touchOpacity: touchOpacity = moved(touchOpacity, by: step, in: Self.touchOpacityRange)
        #endif
        case .haptics: haptics = step > 0
        case .buttons: break
        }
    }

    /// What the confirm button does to it.
    func press(_ row: OptionRow) {
        switch row {
        #if os(macOS)
        case .fullScreen: fullScreen.toggle()
        #endif
        case .detail:
            let all = Detail.allCases
            detail = all[(all.firstIndex(of: detail)! + 1) % all.count]
        case .smoothTextures: smoothTextures.toggle()
        case .fillsScreen: fillsScreen.toggle()
        case .modernControls: modernControls.toggle()
        case .haptics: haptics.toggle()
        default: break
        }
    }

    private func moved(_ value: Double, by step: Int, in range: ClosedRange<Double>) -> Double {
        let tenth = (range.upperBound - range.lowerBound) / 10, now = ((value - range.lowerBound) / tenth).rounded()
        return range.lowerBound + min(max(now + Double(step), 0), 10) * tenth
    }
}

struct OptionsForm: View {
    @Bindable var settings: GameSettings
    let input: InputHub
    /// Where the controller is, if one is in use.
    var marked: OptionRow?
    /// Whether the window has to wait for the options to close before it can follow the switch.
    var fullScreenWaits = false

    var body: some View {
        Form {
            Section("Picture") {
                #if os(macOS)
                Toggle("Full screen", isOn: $settings.fullScreen).row(.fullScreen, marked)
                if fullScreenWaits {
                    Text("This changes when you close the options.").font(.footnote).foregroundStyle(.secondary)
                }
                #endif
                Picker("Sharpness", selection: $settings.detail) {
                    ForEach(GameSettings.Detail.allCases) { Text($0.title).tag($0) }
                }
                .row(.detail, marked)
                Toggle("Smooth textures", isOn: $settings.smoothTextures).row(.smoothTextures, marked)
                Toggle("Stretch the picture", isOn: $settings.fillsScreen).row(.fillsScreen, marked)
                if settings.fillsScreen {
                    Text("The game is drawn for a 4:3 screen. Stretched, it fills a wider one, but everything looks broader.").font(.footnote).foregroundStyle(.secondary)
                }
                LabeledContent("Brightness") {
                    Slider(value: $settings.brightness, in: GameSettings.brightnessRange).accessibilityLabel("Brightness")
                }
                .row(.brightness, marked)
            }
            Section("Sound") {
                LabeledContent("Volume") {
                    Slider(value: $settings.volume, in: GameSettings.volumeRange).accessibilityLabel("Volume")
                }
                .row(.volume, marked)
            }
            Section("Controls") {
                Toggle("Modern controls", isOn: $settings.modernControls).row(.modernControls, marked)
                Text(settings.modernControls ? Self.modern : "As in the original: left and right turn the character, up walks ahead.")
                    .font(.footnote).foregroundStyle(.secondary)
                #if os(iOS)
                LabeledContent("Touch controls") {
                    Slider(value: $settings.touchOpacity, in: GameSettings.touchOpacityRange).accessibilityLabel("Visibility of the touch controls")
                }
                .row(.touchOpacity, marked)
                #endif
                Toggle("Vibration", isOn: $settings.haptics).row(.haptics, marked)
            }
            Section {
                button("Move", Part(pad: .leftThumbstick, "l.joystick"), Part(pad: .directionPad, "dpad")).id(OptionRow.buttons)
                button("Action, confirm", Part(.a, "a.circle"))
                button("Run, cancel", Part(.b, "b.circle"), Part(.x, "x.circle"))
                button("Raise weapon", Part(.leftTrigger, "lt.rectangle.roundedtop"), Part(.rightShoulder, "rb.rectangle.roundedbottom"))
                button("Fire", Part(.rightTrigger, "rt.rectangle.roundedtop"))
                button("Inventory", Part(.y, "y.circle"))
                button("Map", Part(.leftShoulder, "lb.rectangle.roundedbottom"))
                button("Pause", Part(.menu, "line.3.horizontal.circle"))
            } header: {
                Text(input.controller?.vendorName ?? String(localized: "Controller"))
            } footer: {
                Text(input.controller == nil ? "Pair a controller in the Bluetooth settings and it works at once." : "To swap buttons, use Game Controllers in the system settings.")
            }
            #if os(macOS)
            Section("Keyboard and mouse") {
                key("Move", "Arrow keys or W A S D")
                key("Action, confirm", "Space, Return or click")
                key("Run, cancel", "Shift")
                key("Raise weapon", "Option or right click")
                key("Fire", "Click or Space, weapon raised")
                key("Inventory", "Tab")
                key("Map", "M")
                key("Pause", "Esc")
            }
            #endif
        }
        .formStyle(.grouped)
    }

    #if os(macOS)
    private static let modern: LocalizedStringKey = "The character goes where the stick or the direction keys point on the screen. Pushed all the way, the stick runs. The directional pad of a controller keeps the original controls."
    #else
    private static let modern: LocalizedStringKey = "The character goes where the stick points on the screen. Pushed all the way, it runs. The directional pad of a controller keeps the original controls."
    #endif

    /// A part of a controller, with the symbol most of them carry.
    private struct Part {
        let name: String, usual: String
        init(_ button: GCButtonElementName, _ usual: String) { name = button.rawValue; self.usual = usual }
        init(pad: GCDirectionPadElementName, _ usual: String) { name = pad.rawValue; self.usual = usual }
    }

    /// Shown as they are printed on the controller at hand, or as on most others.
    private func button(_ name: LocalizedStringKey, _ parts: Part...) -> some View {
        LabeledContent(name) {
            HStack(spacing: 10) {
                ForEach(parts, id: \.name) { part in
                    let element = input.controller?.input.elements[GCPhysicalInputElementName(rawValue: part.name)]
                    Image(systemName: element?.sfSymbolsName ?? part.usual).accessibilityLabel(element?.localizedName ?? part.name)
                }
            }
            .font(.title3)
        }
    }

    #if os(macOS)
    private func key(_ name: LocalizedStringKey, _ keys: LocalizedStringKey) -> some View {
        LabeledContent(name) { Text(keys).multilineTextAlignment(.trailing) }
    }
    #endif
}

private extension View {
    /// Rings the row the controller is at.
    func row(_ row: OptionRow, _ marked: OptionRow?) -> some View {
        id(row).background {
            RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.18)).strokeBorder(.tint, lineWidth: 2)
                .padding(.horizontal, -8).padding(.vertical, -5)
                .opacity(row == marked ? 1 : 0)
        }
    }
}

struct OptionsSheet: View {
    let settings: GameSettings
    let input: InputHub
    @Environment(\.dismiss) private var dismiss
    @State private var marked = OptionRow.allCases[0]
    #if os(macOS)
    @State private var wasFullScreen: Bool?
    private var fullScreenWaits: Bool { settings.fullScreen != wasFullScreen ?? settings.fullScreen }
    #else
    private let fullScreenWaits = false
    #endif

    var body: some View {
        NavigationStack {
            ScrollViewReader { list in
                OptionsForm(settings: settings, input: input, marked: input.usesController ? marked : nil, fullScreenWaits: fullScreenWaits)
                    .onChange(of: marked) { withAnimation(.easeOut(duration: 0.2)) { list.scrollTo(marked, anchor: marked == .buttons ? .top : .center) } }
            }
            .navigationTitle("Options")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        // As one text: a title bar would show only the picture of a label.
                        if input.usesController { Text("\(Image(systemName: input.symbol(.b, else: "b.circle"))) Done") } else { Text("Done") }
                    }
                    .accessibilityLabel("Done")
                }
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 560)
        .onAppear { wasFullScreen = settings.fullScreen }
        // Esc closes what Esc opens. "Done" already has Return.
        .background { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
        #else
        .handlesGameControllerEvents(matching: .gamepad)
        #endif
        .onAppear { input.onOptions = move }
        .onDisappear { input.onOptions = nil }
    }

    private func move(_ move: InputHub.MenuMove) {
        switch move {
        case .up, .down:
            let all = OptionRow.allCases, i = all.firstIndex(of: marked)! + (move == .up ? -1 : 1)
            if all.indices.contains(i) { marked = all[i] }
        case .left: settings.change(marked, by: -1)
        case .right: settings.change(marked, by: 1)
        case .confirm: settings.press(marked)
        case .cancel, .options: dismiss()
        }
    }
}
