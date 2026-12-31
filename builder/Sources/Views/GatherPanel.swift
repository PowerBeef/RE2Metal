import SwiftUI

/// The first screen: the player's copy goes into the slots, and below is where the app goes.
struct GatherPanel: View {
    @Bindable var builder: Builder
    let isTargeted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            copy
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Caption("Install on")
                MacRow(builder: builder)
                PhoneRow(builder: builder)
            }
        }
        .padding(22)
    }

    @ViewBuilder private var copy: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Caption("Your copy of the game")
                Spacer()
                if !builder.source.isEmpty { Button("Remove") { builder.clearCopy() }.buttonStyle(.link) }
                else if builder.replacesCopy { Button("Keep the Prepared One") { builder.keepCopy() }.buttonStyle(.link) }
            }
            if let conversion = builder.conversion, !builder.replacesCopy {
                PreparedSlot(date: conversion.date, art: builder.workspace.art, isTargeted: isTargeted) { builder.replaceCopy() }
            } else if let folder = builder.source.installed {
                Slot(symbol: "folder.fill", name: folder.lastPathComponent, amount: "Installed copy", isFilled: true, isTargeted: isTargeted).frame(height: 128)
            } else {
                HStack(spacing: 12) {
                    Slot(symbol: "opticaldisc.fill", name: builder.source.installer?.lastPathComponent ?? "setup_resident_evil_2….exe", amount: GameSource.size(of: builder.source.installer),
                         isFilled: builder.source.installer != nil, isTargeted: isTargeted)
                    Slot(symbol: "shippingbox.fill", name: builder.source.data?.lastPathComponent ?? "setup_resident_evil_2…-1.bin", amount: GameSource.size(of: builder.source.data),
                         isFilled: builder.source.data != nil, isTargeted: isTargeted)
                }
                .frame(height: 128)
            }
            if let refusal = builder.refusal {
                Label(refusal, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Look.caution).fixedSize(horizontal: false, vertical: true)
            } else if !builder.hasGame {
                HStack(spacing: 4) {
                    Text("Drop both files of GOG’s offline installer here, or").foregroundStyle(.secondary)
                    Button("choose them…") { FilePanel.chooseInstaller { builder.add($0) } }.buttonStyle(.link)
                }
                .font(.callout)
            }
        }
    }
}

// MARK: Inventory slots

/// A recessed square like those that hold what you carry. The amount in the corner is the size of the file.
private struct Slot: View {
    let symbol: String, name: String, amount: String?, isFilled: Bool, isTargeted: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 42))
                .foregroundStyle(isFilled ? AnyShapeStyle(LinearGradient(colors: [.white, Color(white: 0.62)], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(.white.opacity(0.20)))
                .shadow(color: .black.opacity(isFilled ? 0.6 : 0), radius: 5, y: 4)
                .symbolEffect(.bounce, value: isFilled)
                .frame(maxHeight: .infinity)
            Text(name).font(.caption).foregroundStyle(isFilled ? .primary : .secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if let amount, isFilled { Text(amount).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Look.fine).padding(8) }
        }
        .modifier(SlotFrame(isTargeted: isTargeted, isFilled: isFilled))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(symbol == "shippingbox.fill" ? "Data file" : symbol == "folder.fill" ? "Installed copy" : "Installer")
        .accessibilityValue(isFilled ? "\(name), \(amount ?? "")" : "Empty")
    }
}

private struct SlotFrame: ViewModifier {
    let isTargeted: Bool, isFilled: Bool

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 12).fill(LinearGradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.13), Color(red: 0.07, green: 0.11, blue: 0.27)], startPoint: .top, endPoint: .bottom)
                    .shadow(.inner(color: .black.opacity(0.8), radius: 7, y: 4)))
                    .opacity(0.82)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(
                    isTargeted ? AnyShapeStyle(Look.fine) : AnyShapeStyle(LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.34)], startPoint: .top, endPoint: .bottom)),
                    lineWidth: isTargeted ? 2 : 1)
            }
            .shadow(color: Look.fine.opacity(isTargeted ? 0.45 : 0), radius: 12)
            .animation(.smooth(duration: 0.2), value: isTargeted)
    }
}

/// The game was converted before. From here on its own pictures can be shown: they are the player's.
private struct PreparedSlot: View {
    let date: Date, art: URL, isTargeted: Bool, replace: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            GameArt(folder: art, height: 104)
            VStack(alignment: .leading, spacing: 3) {
                Text("Resident Evil 2").font(.headline)
                Text("Prepared on \(date.formatted(.dateTime.day().month(.wide)))").font(.callout).foregroundStyle(.secondary)
                Button("Use Another Copy") { replace() }.buttonStyle(.link).font(.callout).padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(height: 128)
        .modifier(SlotFrame(isTargeted: isTargeted, isFilled: true))
    }
}

/// Leon and Claire, from the player's own copy.
struct GameArt: View {
    let folder: URL, height: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            ForEach(["leon", "claire"], id: \.self) { name in
                if let image = NSImage(contentsOf: folder.appending(path: "\(name).png")) {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(336 / 456, contentMode: .fill)
                        .frame(width: height * 336 / 456, height: height)
                        .clipShape(.rect(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.18)) }
                }
            }
        }
        .accessibilityElement()
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("Leon and Claire")
    }
}

// MARK: Where to

private struct Destination<Detail: View>: View {
    let symbol: String, name: String
    @Binding var isOn: Bool
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).fontWeight(.medium).accessibilityHidden(true)  // the switch says it
                detail
            }
            Spacer()
            Toggle(name, isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(Look.action)
        }
    }
}

private struct MacRow: View {
    @Bindable var builder: Builder

    var body: some View {
        Destination(symbol: "macbook", name: "This Mac", isOn: $builder.forMac) {
            Menu("In \(builder.applications.lastPathComponent)") {
                Button("Applications") { builder.applications = URL(filePath: "/Applications", directoryHint: .isDirectory) }
                Button("Other Folder…") { FilePanel.chooseFolder { builder.applications = $0 } }
            }
            .menuStyle(.button).buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).fixedSize()
            .accessibilityLabel("Install in \(builder.applications.lastPathComponent)")
        }
    }
}

private struct PhoneRow: View {
    @Bindable var builder: Builder

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Destination(symbol: "iphone", name: "iPhone or iPad", isOn: $builder.forPhone) {
                Text(status).font(.callout).foregroundStyle(builder.forPhone && builder.phone?.obstacle != nil ? AnyShapeStyle(Look.caution) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if builder.forPhone { details.padding(.leading, 42).transition(.opacity) }
        }
    }

    private var status: String {
        guard builder.forPhone else { return "iOS 27, with an A14 chip or later" }
        guard let phone = builder.phone else { return builder.hasLookedForPhones ? "Connect it with a cable and unlock it." : "Looking for your device…" }
        return phone.obstacle ?? "Ready"
    }

    @ViewBuilder private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            if !builder.phones.isEmpty {
                GridRow {
                    Text("Device").foregroundStyle(.secondary)
                    Picker("Device", selection: Binding { builder.phone?.id } set: { builder.phoneID = $0 }) {
                        ForEach(builder.phones) { Text($0.name).tag(Optional($0.id)) }
                    }.labelsHidden()
                }
            }
            GridRow {
                Text("Signed by").foregroundStyle(.secondary)
                if builder.teams.isEmpty {
                    Button("Add Your Apple Account in Xcode…") { NSWorkspace.shared.open(Needs.xcode) }
                        .buttonStyle(.link)
                } else {
                    Picker("Signed by", selection: Binding { builder.team?.id } set: { builder.teamID = $0 }) {
                        ForEach(builder.teams) { Text($0.isFree ? "\($0.name) (free)" : $0.name).tag(Optional($0.id)) }
                    }.labelsHidden()
                }
            }
            if let team = builder.team {
                GridRow {
                    Text("Identifier").foregroundStyle(.secondary)
                    TextField("Identifier", text: $builder.customAppID, prompt: Text(team.appID)).textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel("App identifier")
                        .help("Every app needs an identifier nobody else uses. Keep it to update an app that is already on the device.")
                }
            }
        }
        .font(.callout).controlSize(.small)
        if builder.team?.isFree == true {
            Text("With a free Apple account the app runs for seven days. Build again to renew it; your saves stay.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
