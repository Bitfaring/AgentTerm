import SwiftUI

/// Settings > Key Bar: which keys are over the keyboard, and in which order.
struct KeyBarSettingsScreen: View {
    @ObservedObject var layout: KeyBarLayout
    @State private var addsCombination = false

    var body: some View {
        List {
            Section {
                if layout.keys.isEmpty {
                    Text(KeyBarWords.none).foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) { ForEach(layout.keys) { KeyCap(key: $0) } }
                    }
                    .accessibilityHidden(true)
                }
            }
            Section {
                ForEach(layout.keys) { key in
                    HStack(spacing: 14) {
                        KeyCap(key: key).accessibilityHidden(true)
                        Text(key.name)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("bar-key")
                }
                .onDelete { layout.remove(at: $0) }
                .onMove { layout.move(from: $0, to: $1) }
            } header: {
                Text(KeyBarWords.inTheBar)
            } footer: {
                Text(KeyBarWords.detail)
            }
            Section(KeyBarWords.more) {
                // Known by another name than in the bar: as the same row moved
                // there, it came without its minus and its handle.
                ForEach(layout.more, id: \.label) { key in
                    Button {
                        withAnimation { layout.add(key) }
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "plus.circle.fill").symbolRenderingMode(.multicolor).font(.title3)
                            KeyCap(key: key)
                            Text(key.name)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(key.name)")
                    .accessibilityIdentifier("add-key-\(key.name)")
                }
                Button(KeyBarWords.add) { addsCombination = true }
                    .accessibilityIdentifier("add-combination")
            }
        }
        // To be moved and taken out at once, without an Edit before it.
        .environment(\.editMode, .constant(.active))
        .navigationTitle(KeyBarWords.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(KeyBarWords.reset) { withAnimation { layout.reset() } }
                    .disabled(layout.isStandard)
                    .accessibilityIdentifier("key-bar-reset")
            }
        }
        .sheet(isPresented: $addsCombination) {
            CombinationPicker(layout: layout)
                .presentationDetents([.medium])
                .preferredColorScheme(.dark)
                .tint(Palette.tint)
        }
    }
}

/// A key as it looks in the bar.
struct KeyCap: View {
    let key: BarKey

    var body: some View {
        Text(key.label)
            .font(.system(size: 15, weight: .medium, design: .monospaced))
            .frame(minWidth: 40, minHeight: 36)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.raised))
    }
}

private struct CombinationPicker: View {
    @ObservedObject var layout: KeyBarLayout
    @State private var modifier = BarKey.Modifier.control
    @State private var letter = "A"
    @Environment(\.dismiss) private var dismiss

    private var key: BarKey? { BarKey.combination(modifier, letter) }

    var body: some View {
        NavigationStack {
            Form {
                Picker(KeyBarWords.held, selection: $modifier) {
                    ForEach(BarKey.Modifier.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("combination-held")
                Picker(KeyBarWords.letter, selection: $letter) {
                    ForEach(BarKey.letters, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.wheel)
                .accessibilityIdentifier("combination-letter")
            }
            .navigationTitle(KeyBarWords.add)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        if let key { layout.add(key) }
                        dismiss()
                    }
                    .disabled(key.map(layout.keys.contains) ?? true)
                    .accessibilityIdentifier("combination-add")
                }
            }
        }
    }
}
