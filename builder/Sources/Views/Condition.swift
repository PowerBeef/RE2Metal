import SwiftUI

/// The state of this Mac, as a heartbeat.
enum Condition {
    case fine, caution, danger

    var word: String { switch self { case .fine: "Fine"; case .caution: "Caution"; case .danger: "Danger" } }
    var color: Color { switch self { case .fine: Look.fine; case .caution: Look.caution; case .danger: Look.danger } }
    fileprivate var beats: Double { switch self { case .fine: 1.0; case .caution: 1.5; case .danger: 2.2 } }  // a second
    fileprivate var height: Double { switch self { case .fine: 1; case .caution: 0.75; case .danger: 0.5 } }
}

struct ConditionPanel: View {
    let builder: Builder

    private var condition: Condition { builder.stage == .failed ? .danger : builder.needs.isEmpty ? .fine : .caution }
    private var line: String {
        switch builder.stage {
        case .failed: "The last build stopped"
        case .working: "Building"
        case .finished: "All done"
        case .gathering: builder.isChecking ? "Checking this Mac…" : builder.needs.isEmpty ? "This Mac has all it needs" : "Before this Mac can build"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Heartbeat(condition: condition, isWorking: builder.stage == .working).frame(width: 190, height: 62)
                VStack(alignment: .leading, spacing: 2) {
                    Caption("Condition")
                    Text(condition.word).font(.title2.weight(.bold)).foregroundStyle(condition.color).contentTransition(.interpolate)
                    Text(line).font(.callout).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
            }
            if builder.stage == .gathering, !builder.needs.isEmpty {
                VStack(spacing: 10) { ForEach(builder.needs) { NeedRow(need: $0, builder: builder) } }
            }
        }
        .padding(16)
        .frame(width: 430, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

private struct NeedRow: View {
    let need: Need, builder: Builder

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Look.caution).accessibilityLabel("Missing")
            VStack(alignment: .leading, spacing: 1) {
                Text(need.title).fontWeight(.medium)
                if builder.fixing == need.id { WorkLine(text: builder.fixingLine) }
                else if builder.fixingFailed == need.id { Text("That did not work: \(builder.fixingLine)").font(.callout).foregroundStyle(Look.danger).lineLimit(2) }
                else { Text(need.detail).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            if let button = need.button, builder.fixing != need.id {
                Button(button) { builder.fix(need) }.disabled(builder.fixing != nil)
            }
        }
    }
}

/// What a running installer says at the moment.
private struct WorkLine: View {
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
    }
}

/// A line that a bright point draws again and again, on a small dark screen.
private struct Heartbeat: View {
    let condition: Condition, isWorking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var isActive

    private let sweep = 2.6  // seconds from left to right

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !isActive && !isWorking)) { time in
            Canvas { context, size in
                var grid = Path()
                for x in stride(from: 0, to: size.width, by: 12) { grid.addRect(CGRect(x: x, y: 0, width: 0.5, height: size.height)) }
                for y in stride(from: 2, to: size.height, by: 12) { grid.addRect(CGRect(x: 0, y: y, width: size.width, height: 0.5)) }
                context.fill(grid, with: .color(condition.color.opacity(0.13)))

                let now = reduceMotion ? sweep * 0.999 : time.date.timeIntervalSinceReferenceDate
                let head = (now / sweep).truncatingRemainder(dividingBy: 1)
                let parts = 48
                for part in 0..<parts {
                    let from = Double(part) / Double(parts), to = Double(part + 1) / Double(parts)
                    let age = (head - to + 1).truncatingRemainder(dividingBy: 1)  // 0 just drawn, 1 about to be drawn over
                    var line = Path()
                    for i in 0...6 {
                        let x = from + (to - from) * Double(i) / 6
                        let drawn = now - ((head - x + 1).truncatingRemainder(dividingBy: 1)) * sweep
                        let point = CGPoint(x: x * size.width, y: size.height * (0.62 - 0.50 * condition.height * Self.pulse(drawn * condition.beats)))
                        if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
                    }
                    let light = reduceMotion ? 0.9 : max(0, 1 - age * 1.15)
                    context.stroke(line, with: .color(condition.color.opacity(light * 0.25)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    context.stroke(line, with: .color(condition.color.opacity(light)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .background(Color(red: 0.02, green: 0.05, blue: 0.04).opacity(0.85))
        .clipShape(.rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.14)) }
        .animation(.smooth, value: condition)
        .accessibilityHidden(true)
    }

    /// One beat of an electrocardiogram for every whole number.
    private static func pulse(_ beat: Double) -> Double {
        let t = beat - beat.rounded(.down)
        func wave(_ at: Double, _ width: Double, _ height: Double) -> Double { height * exp(-pow((t - at) / width, 2)) }
        return wave(0.20, 0.030, 0.13) + wave(0.300, 0.011, -0.14) + wave(0.325, 0.013, 1) + wave(0.355, 0.013, -0.30) + wave(0.55, 0.05, 0.22)
    }
}
