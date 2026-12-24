import AgentTermKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// What is over the window until it is done.
struct Dialog: View {
    let model: WindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.popup {
            case .pair: PairDialog(model: model)
            case .addComputer(let link): AddComputerDialog(model: model, link: link)
            case .folders: FoldersDialog(model: model)
            case .options: OptionsDialog(model: model)
            case .plugins: PluginsDialog(model: model)
            case .offer: OfferDialog(model: model)
            case nil: EmptyView()
            }
            // It may say why what was asked for here cannot be.
            MessageBanner(model: model)
        }
        .padding(24)
        .background(Theme.panel)
        .foregroundStyle(Theme.text)
        .tint(Theme.main)
        .font(.system(size: 13))
        .preferredColorScheme(.dark)
    }
}

private struct Title: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 16, weight: .semibold)) }
}

/// Buttons at the lower right, the main one last.
private struct Foot<Others: View>: View {
    let main: String
    var isReady = true
    let act: () -> Void
    @ViewBuilder var others: Others

    var body: some View {
        HStack {
            Spacer()
            others
            Button(main, action: act).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!isReady)
        }
        .controlSize(.large)
    }
}

struct PairDialog: View {
    let model: WindowModel
    @State private var isCopied = false

    var body: some View {
        let state = model.state
        Title(text: Words.pair)
        Text(Words.pairSteps).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        TimelineView(.periodic(from: .now, by: 1)) { time in
            let left = model.pairing.map { Int($0.ends.timeIntervalSince(time.date)) } ?? 0
            VStack(spacing: 8) {
                Group {
                    if state.paired != nil {
                        Image(systemName: "checkmark.circle").font(.system(size: 64)).foregroundStyle(Theme.green)
                    } else if let pairing = model.pairing, left > 0 {
                        Code(link: pairing.link)
                    } else if let reason = state.unreachable {
                        Text(reason).foregroundStyle(Theme.orange).multilineTextAlignment(.center)
                    } else if model.pairing == nil {
                        ProgressView(Words.pairWait).controlSize(.small)
                    }
                }
                .frame(width: 392, height: 220)
                Text(state.paired.map(Words.paired) ?? (left > 0 ? Words.good(for: left) : " "))
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
        }
        if !state.devices.isEmpty {
            Text(Words.devices).fontWeight(.semibold)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(state.devices) { device in
                        HStack {
                            Image(systemName: "iphone").foregroundStyle(device.isConnected ? Theme.green : Theme.faint)
                            Text(device.name).lineLimit(1)
                            Spacer()
                            IconButton(symbol: "trash", label: Words.remove) { model.act("removeDevice", device.id) }
                        }
                    }
                }
            }
            .frame(width: 392).frame(maxHeight: 150).fixedSize(horizontal: false, vertical: true)
        }
        Foot(main: Words.ok, act: model.closePopup) {
            if state.paired == nil, let pairing = model.pairing, pairing.ends > .now {
                Button(isCopied ? Words.copied : Words.copyLink) {
                    NSPasteboard.general.clearContents()
                    isCopied = NSPasteboard.general.setString(pairing.link, forType: .string)
                }
            } else if state.paired != nil || model.pairing != nil || state.unreachable != nil {
                Button(Words.pairAgain) {
                    isCopied = false
                    model.pairDevice()
                }
            }
        }
        .frame(width: 392)
    }

    private struct Code: View {
        let link: String

        var body: some View {
            if let image = Self.image(link) {
                Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
                    .padding(10).background(.white, in: .rect(cornerRadius: 6))
                    .accessibilityLabel(Words.link)
            }
        }

        static func image(_ link: String) -> NSImage? {
            let filter = CIFilter.qrCodeGenerator()
            (filter.message, filter.correctionLevel) = (Data(link.utf8), "L")
            guard let output = filter.outputImage else { return nil }
            let image = NSImage(size: output.extent.size)
            image.addRepresentation(NSCIImageRep(ciImage: output))
            return image
        }
    }
}

struct AddComputerDialog: View {
    let model: WindowModel
    @State var link: String

    var body: some View {
        let adding = model.state.adding
        let isUnderWay = adding != nil && adding?.problem == nil
        VStack(alignment: .leading, spacing: 14) {
            Title(text: Words.addTitle)
            Text(Words.addSteps).foregroundStyle(Theme.dim)
            Text(Words.addNetwork).foregroundStyle(Theme.dim)
            TextField(Words.link, text: $link, prompt: Text("agentterm://pair?…"))
                .textFieldStyle(.roundedBorder).onSubmit(pair)
            if let problem = adding?.problem { Text(problem).foregroundStyle(Theme.orange) }
            Foot(main: isUnderWay ? Words.adding : Words.add, isReady: !isUnderWay && !link.isEmpty, act: pair) {
                Button(Words.cancel, role: .cancel, action: model.closePopup)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 440)
    }

    private func pair() { model.act("pair", link) }
}

/// The folders of another computer.
struct FoldersDialog: View {
    let model: WindowModel

    var body: some View {
        let listing = model.state.listing
        VStack(alignment: .leading, spacing: 12) {
            Title(text: Words.folder(on: model.state.computer?.name ?? ""))
            Text(listing.map { $0.path.isEmpty ? Words.drives : $0.path } ?? Words.loadingFolders)
                .foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
            List {
                if let parent = listing?.parent {
                    line("arrow.up", Words.enclosing) { model.act("listFolders", parent) }
                }
                if let listing, listing.folders.isEmpty { Text(Words.noFolders).foregroundStyle(Theme.dim) }
                ForEach(listing?.folders ?? [], id: \.self) { folder in
                    line("folder", folder) { model.act("lookInto", folder) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.canvas, in: .rect(cornerRadius: 6))
            Foot(main: Words.openThis, isReady: listing.map { !$0.path.isEmpty } ?? false) {
                if let listing { model.open(folder: listing.path) }
            } others: {
                Button(Words.cancel, role: .cancel, action: model.closePopup)
            }
        }
        .frame(width: 480, height: 460)
    }

    private func line(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct OptionsDialog: View {
    private static let page = "https://bitfaring.com/products/agentterm/"
    private static let source = "https://github.com/Bitfaring/AgentTerm"

    @Bindable var model: WindowModel
    @State private var startsAtLogin = Autostart.isOn

    var body: some View {
        Title(text: Words.options)
        Form {
            terminal
            general
        }
        .formStyle(.grouped)
        .tint(Theme.blue)
        .scrollContentBackground(.hidden)
        .frame(width: 540, height: 540)
        HStack {
            Text("\(Words.app) \(AppDelegate.version)").font(.system(size: 12)).foregroundStyle(Theme.faint)
            Button(Words.projectPage) { model.browse(Self.page) }
            Button(Words.source) { model.browse(Self.source) }
            Foot(main: Words.done, act: model.closePopup) {}
        }
        .buttonStyle(.link)
    }

    private var terminal: some View {
        let host = model.state.settings
        return Section(Words.terminalHeading) {
            if let host {
                Picker(selection: Binding(get: { host.shell }, set: { change(.init(shell: $0)) })) {
                    ForEach(host.shells, id: \.self) { Text($0) }
                } label: {
                    Named(title: Words.shell, detail: Words.shellDetail)
                }
            } else {
                Text(Words.shellThere)
            }
            LabeledContent(Words.font) {
                HStack {
                    Picker(Words.font, selection: $model.settings.font) {
                        Text(Words.usualFont).tag("")
                        ForEach(Self.fonts, id: \.self) { Text($0) }
                    }
                    .labelsHidden()
                    Stepper(value: $model.settings.fontSize, in: 8...40) {
                        Text(model.settings.fontSize.formatted()).monospacedDigit()
                    }
                    .help(Words.fontSize).accessibilityLabel(Words.fontSize)
                }
            }
            Picker(Words.cursor, selection: $model.settings.cursor) {
                Text(Words.cursorBlock).tag(CursorShape.block)
                Text(Words.cursorLine).tag(CursorShape.underline)
                Text(Words.cursorBar).tag(CursorShape.bar)
            }
            .pickerStyle(.segmented)
            Toggle(Words.blinks, isOn: $model.settings.blinks)
            Toggle(isOn: $model.settings.optionIsAlt) {
                Named(title: Words.optionIsAlt, detail: Words.optionIsAltDetail)
            }
            if let host {
                VStack(alignment: .leading) {
                    Named(title: Words.startup, detail: Words.startupDetail)
                    TextEditor(text: Binding(get: { model.startup ?? host.startup }, set: { model.startup = $0 }))
                        .font(.system(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden).padding(4).frame(height: 52)
                        .background(Theme.canvas, in: .rect(cornerRadius: 4))
                }
            }
        }
    }

    private var general: some View {
        Section(Words.general) {
            Toggle(isOn: Binding(get: { startsAtLogin }, set: setAutostart)) {
                Named(title: Words.autostart, detail: Words.autostartDetail)
            }
            if let isAwake = model.state.settings?.keepAwake {
                Toggle(isOn: Binding(get: { isAwake }, set: { change(.init(keepAwake: $0)) })) {
                    Named(title: Words.keepAwake, detail: Words.keepAwakeDetail)
                }
            }
            Toggle(isOn: $model.settings.notifies) { Named(title: Words.bounces, detail: Words.bouncesDetail) }
            LabeledContent {
                Button(Words.restart, action: model.askRestart).buttonStyle(.bordered)
            } label: {
                Named(title: Words.host, detail: Words.hostDetail)
            }
        }
    }

    /// The families whose characters are all as wide.
    private static let fonts: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = names.compactMap { NSFont(name: $0, size: 12)?.familyName }
        return Set(families.filter { !$0.hasPrefix(".") }).sorted()
    }()

    private func change(_ change: SettingsChange) { model.core?.act("changeSettings", json: change) }

    private func setAutostart(_ isOn: Bool) {
        do { try Autostart.set(isOn) } catch { model.say(error.localizedDescription) }
        // As it is, not as it was asked for.
        startsAtLogin = Autostart.isOn
    }

    /// What a setting is, which `detail` explains under the pointer.
    private struct Named: View {
        let title: String
        let detail: String
        var body: some View { Text(title).help(detail).accessibilityHint(detail) }
    }
}

/// The plugins of the computer: those that are there, and those that can be.
struct PluginsDialog: View {
    let model: WindowModel

    var body: some View {
        let (state, market) = (model.state, model.state.market)
        Title(text: Words.plugins)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(state.plugins) { plugin in
                    About(plugin: plugin) {
                        Toggle(plugin.name, isOn: Binding(get: { plugin.isOn }, set: { turn(plugin, $0) }))
                            .toggleStyle(.switch).tint(Theme.blue).controlSize(.small).labelsHidden()
                        IconButton(symbol: "trash", label: Words.remove) { model.askRemove(plugin) }
                    }
                }
                Text(Words.market.uppercased()).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.faint)
                ForEach(market?.plugins ?? []) { plugin in
                    About(plugin: plugin) {
                        Button(plugin.replaces == nil ? Words.install : Words.update) { model.act("lookAtPlugin", plugin.id) }
                    }
                }
                if let problem = market?.problem {
                    Text(problem).foregroundStyle(Theme.orange)
                } else if market == nil {
                    Text(Words.marketWait).foregroundStyle(Theme.dim)
                } else if market?.plugins.isEmpty == true {
                    Text(Words.marketEmpty).foregroundStyle(Theme.dim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 520, height: 420)
        Foot(main: Words.done, act: model.closePopup) { Button(Words.installFile, action: model.choosePluginFile) }
    }

    private func turn(_ plugin: Plugin, _ isOn: Bool) {
        struct Switch: Encodable {
            let id: String
            let isOn: Bool
        }
        model.core?.act("switchPlugin", json: Switch(id: plugin.id, isOn: isOn))
    }

    private struct About<Controls: View>: View {
        let plugin: Plugin
        @ViewBuilder let controls: Controls

        var body: some View {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(plugin.name).fontWeight(.semibold)
                        Text(plugin.version).font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                    Text(plugin.problem ?? plugin.description).font(.system(size: 12.5))
                        .foregroundStyle(plugin.problem == nil ? Theme.dim : Theme.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                controls
            }
        }
    }
}

/// What the plugin is and may do, before it is there.
struct OfferDialog: View {
    let model: WindowModel

    var body: some View {
        if let plugin = model.state.offered {
            VStack(alignment: .leading, spacing: 10) {
                Title(text: Words.installQuestion(plugin.name))
                Text(Words.version(plugin.version, replacing: plugin.replaces))
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                Text(plugin.description).foregroundStyle(Theme.dim)
                Text(plugin.may.isEmpty ? Words.mayNothing : Words.may).fontWeight(.semibold)
                ForEach(plugin.may, id: \.self) { what in
                    Label {
                        Text(what)
                    } icon: {
                        Image(systemName: "checkmark").foregroundStyle(Theme.orange)
                    }
                }
                Foot(main: Words.install, act: model.takeOffer) {
                    Button(Words.cancel, role: .cancel, action: model.closePopup)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 420)
        }
    }
}
