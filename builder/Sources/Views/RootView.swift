import SwiftUI

struct RootView: View {
    let builder: Builder
    @State private var isTargeted = false
    @State private var showsReport = false
    @Namespace private var glass

    var body: some View {
        ZStack {
            SaveRoom(morning: builder.stage == .finished ? 1 : builder.stage == .working ? builder.progress * 0.8 : 0)
                .animation(.easeInOut(duration: 1.6), value: builder.stage)
            GlassEffectContainer(spacing: 20) {
                HStack(alignment: .bottom, spacing: 24) {
                    VStack(alignment: .leading, spacing: 0) {
                        headline
                        Spacer(minLength: 24)
                        ConditionPanel(builder: builder)
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 14) {
                        Spacer(minLength: 0)
                        panel
                            .frame(width: 424)
                            .glassEffect(.regular, in: .rect(cornerRadius: 28))
                            .glassEffectID("panel", in: glass)
                        actions.frame(width: 424)
                    }
                }
                .padding(28)
            }
        }
        .animation(.smooth(duration: 0.5), value: builder.stage)
        .animation(.smooth(duration: 0.35), value: builder.source)
        .animation(.smooth(duration: 0.35), value: builder.needs)
        .animation(.smooth(duration: 0.35), value: builder.forPhone)
        .animation(.smooth(duration: 0.35), value: builder.refusal)
        .dropDestination(for: URL.self) { urls, _ in
            guard builder.stage != .working else { return false }
            builder.add(urls)
            return true
        } isTargeted: { isTargeted = $0 && builder.stage == .gathering }
        .task { await builder.check() }
        .task(id: builder.forPhone) {
            // Phones come and go while the window is open.
            while !Task.isCancelled, builder.forPhone { await builder.lookForPhones(); try? await Task.sleep(for: .seconds(6)) }
        }
        .sheet(isPresented: $showsReport) { ReportSheet(log: builder.trouble?.log ?? "") }
    }

    // MARK: What the typewriter says

    private var headline: some View {
        VStack(alignment: .leading, spacing: 12) {
            TypedText(text: words.title).font(Look.typed(36, .largeTitle)).lineSpacing(2)
            Text(words.text).font(.title3).foregroundStyle(.secondary).lineSpacing(3)
                .contentTransition(.opacity).animation(.default, value: words.text)
        }
        .frame(width: 420, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 22)
        .shadow(color: .black.opacity(0.6), radius: 8)
    }

    private var words: (title: String, text: String) {
        switch builder.stage {
        case .gathering where builder.hasGame && builder.obstacle == nil:
            ("Everything is here.", builder.source.isEmpty ? "Your game is prepared. Building takes less than a minute." : "Preparing your copy and building the app takes about a minute on a recent Mac.")
        case .gathering where builder.hasGame:
            ("Almost there.", "\(builder.obstacle ?? "").")
        case .gathering:
            ("Bring your own copy.", "RE2Metal turns Resident Evil 2 from GOG into an app for this Mac and your iPhone. Your files stay on this Mac.")
        case .working:
            ("Working through the night.", builder.currentStep.map { "\($0.title)…" } ?? "")
        case .finished:
            ("It’s morning.", "RE2Metal is ready to play.")
        case .failed:
            ((builder.trouble?.title ?? "That did not work") + ".", builder.trouble?.advice ?? "")
        }
    }

    // MARK: The panel and what can be done

    @ViewBuilder private var panel: some View {
        switch builder.stage {
        case .gathering: GatherPanel(builder: builder, isTargeted: isTargeted).transition(.opacity)
        case .working, .failed: WorkPanel(builder: builder).transition(.opacity)
        case .finished: FinishPanel(builder: builder).transition(.opacity)
        }
    }

    @ViewBuilder private var actions: some View {
        switch builder.stage {
        case .gathering:
            BigButton(builder.obstacle ?? (builder.forMac && builder.forPhone ? "Build and Install on Both" : "Build and Install"), isMain: true) { builder.start() }
                .disabled(builder.obstacle != nil)
                .glassEffectID("main", in: glass)
        case .working:
            BigButton("Stop") { builder.stop() }.keyboardShortcut(.cancelAction).glassEffectID("main", in: glass)
        case .failed:
            HStack(spacing: 12) {
                BigButton("Show Report") { showsReport = true }
                if let button = builder.trouble?.button { BigButton(button, isMain: true) { builder.fixTrouble() } }
                else { BigButton(builder.trouble?.isAboutTheCopy == true ? "Choose Another Copy" : "Try Again", isMain: true) { builder.startOver() } }
            }
            .glassEffectID("main", in: glass)
        case .finished:
            HStack(spacing: 12) {
                BigButton("Build Again") { builder.startOver() }
                if builder.steps.contains(where: { $0.kind == .installMac }) { BigButton("Play", isMain: true) { builder.play() } }
            }
            .glassEffectID("main", in: glass)
        }
    }
}

/// The buttons under the panel. The main one is the only tinted glass in the window.
private struct BigButton: View {
    let title: String, isMain: Bool, action: () -> Void
    init(_ title: String, isMain: Bool = false, action: @escaping () -> Void) { (self.title, self.isMain, self.action) = (title, isMain, action) }

    var body: some View {
        let button = Button(action: action) { Text(title).fontWeight(.semibold).frame(maxWidth: .infinity).contentTransition(.opacity) }
            .controlSize(.extraLarge).buttonBorderShape(.capsule)
        if isMain { button.buttonStyle(.glassProminent).tint(Look.action).keyboardShortcut(.defaultAction) } else { button.buttonStyle(.glass) }
    }
}

private struct ReportSheet: View {
    let log: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Report").font(.headline)
            ScrollView { Text(log.isEmpty ? "Nothing was written." : log).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                .background(.black.opacity(0.35), in: .rect(cornerRadius: 10))
            HStack {
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(log, forType: .string) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 420)
    }
}
