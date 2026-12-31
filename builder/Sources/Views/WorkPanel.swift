import SwiftUI

/// The sheet of paper on which the work is reported, step by step.
struct WorkPanel: View {
    let builder: Builder

    private var hasFailed: Bool { builder.stage == .failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Text(Int(builder.progress * 100), format: .number).font(.system(size: 64, weight: .semibold, design: .rounded)))\(Text(" %").font(.system(size: 26, weight: .medium, design: .rounded)).foregroundStyle(.secondary))")
                    .monospacedDigit().contentTransition(.numericText(value: builder.progress)).animation(.smooth, value: Int(builder.progress * 100))
                    .accessibilityLabel("\(Int(builder.progress * 100)) percent done")
                Spacer()
                if hasFailed { Label("Stopped", systemImage: "xmark.octagon.fill").foregroundStyle(Look.danger).fontWeight(.medium) }
            }
            Page {
                VStack(alignment: .leading, spacing: 11) { ForEach(builder.steps) { line($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(22)
    }

    private func line(_ step: Step) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch step.state {
                case .done: Image(systemName: "checkmark")
                case .running where hasFailed: Image(systemName: "xmark").foregroundStyle(Color(red: 0.65, green: 0.10, blue: 0.08))
                case .running: Image(systemName: "arrow.right").symbolEffect(.wiggle.right, options: .repeat(.periodic(delay: 1.2)))
                case .waiting: Text(" ")
                }
            }
            .font(.callout.weight(.semibold)).frame(width: 16)
            Text(step.title)
            Spacer(minLength: 8)
            if let note = step.note { Text(note).monospacedDigit().opacity(0.72).lineLimit(1) }
        }
        .font(Look.typed(14, bold: step.state == .running))
        .foregroundStyle(Look.ink.opacity(step.state == .waiting ? 0.55 : 1))
        .accessibilityElement(children: .combine)
        .accessibilityValue(step.state == .done ? "Done" : step.state == .running ? hasFailed ? "Stopped here" : "In progress" : "Waiting")
    }
}

/// Typewriter paper that has been in the room for a while.
struct Page<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 18).padding(.vertical, 20)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: [Look.paper, Color(red: 0.84, green: 0.79, blue: 0.67)], startPoint: .top, endPoint: .bottom))
                    .overlay { RadialGradient(colors: [.clear, Color(red: 0.45, green: 0.33, blue: 0.16).opacity(0.20)], center: .center, startRadius: 90, endRadius: 290).clipShape(.rect(cornerRadius: 5)) }
                    .shadow(color: .black.opacity(0.5), radius: 9, y: 5)
            }
            .environment(\.colorScheme, .light)
    }
}

/// The end: the player's own Leon and Claire, and where to find the app.
struct FinishPanel: View {
    let builder: Builder

    private func did(_ kind: Step.Kind) -> Bool { builder.steps.contains { $0.kind == kind } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            GameArt(folder: builder.workspace.art, height: 252).frame(maxWidth: .infinity)
            if did(.installMac) {
                result("macbook", "On this Mac", "RE2Metal is in \(builder.applications.lastPathComponent).") {
                    Button("Show in Finder") { builder.reveal() }.buttonStyle(.link)
                }
            }
            if did(.installPhone) {
                result("iphone", "On \(builder.phone?.name ?? "your device")", phoneNote) { EmptyView() }
            }
        }
        .padding(22)
    }

    private var phoneNote: String {
        var note = "If it does not open, trust it in Settings › General › VPN & Device Management."
        if let expiry = builder.phoneExpiry { note = "Works until \(expiry.formatted(date: .long, time: .omitted)). Build again before then to renew it. " + note }
        return note
    }

    private func result(_ symbol: String, _ title: String, _ text: String, @ViewBuilder button: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            button()
        }
    }
}
