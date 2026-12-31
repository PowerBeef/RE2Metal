import SwiftUI

/// Colours that mean something, and the two voices of the app: the typewriter tells the
/// story, the system font labels the controls.
enum Look {
    static let fine = Color(red: 0.45, green: 0.93, blue: 0.60)
    static let caution = Color(red: 0.98, green: 0.74, blue: 0.33)
    static let danger = Color(red: 1.00, green: 0.42, blue: 0.36)
    static let action = Color(red: 0.13, green: 0.50, blue: 0.33)
    static let paper = Color(red: 0.90, green: 0.86, blue: 0.76)
    static let ink = Color(red: 0.13, green: 0.11, blue: 0.10)

    static func typed(_ size: CGFloat, _ style: Font.TextStyle = .body, bold: Bool = false) -> Font {
        .custom(bold ? "AmericanTypewriter-Semibold" : "AmericanTypewriter", size: size, relativeTo: style)
    }
}

/// The small capitals above a group of controls.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).textCase(.uppercase).kerning(1.4).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A sentence that appears as if the typewriter on the desk wrote it.
struct TypedText: View {
    let text: String
    @State private var start = Date.now
    @State private var isTyping = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pace = 0.035

    var body: some View {
        TimelineView(.animation(minimumInterval: pace, paused: reduceMotion || !isTyping)) { time in
            let count = reduceMotion || !isTyping ? text.count : min(text.count, shown(time.date))
            // The rest is there but invisible, so that lines do not jump while they fill.
            Text("\(Text(text.prefix(count)))\(Text(text.dropFirst(count)).foregroundStyle(.clear))")
        }
        .accessibilityElement()
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(text)
        .onChange(of: text) { (start, isTyping) = (.now, true) }
        .task(id: text) {
            guard (try? await Task.sleep(for: .seconds(Double(text.count + 4) * pace))) != nil else { return }
            isTyping = false
        }
    }
    private func shown(_ date: Date) -> Int { max(0, Int(date.timeIntervalSince(start) / pace)) }
}
