import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// Picks any folder on a computer to start an agent in.
struct BrowseSheet: View {
    @ObservedObject var link: MacLink
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    private var listing: DirectoryListing? { link.listing }
    private var name: String {
        guard let listing else { return "Folders" }
        return listing.isHome ? "Home" : (listing.path == "/" ? "Macintosh HD" : HostPath.name(listing.path))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let listing {
                    List {
                        if let parent = listing.parent {
                            Button {
                                link.browse(parent)
                            } label: {
                                Label("Up to \(parent == "/" ? "Macintosh HD" : HostPath.name(parent))", systemImage: "arrow.up")
                                    .foregroundStyle(.secondary)
                            }
                            .listRowBackground(Palette.panel)
                        }
                        ForEach(listing.folders, id: \.self) { folder in
                            Button {
                                link.browse((listing.path as NSString).appendingPathComponent(folder))
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill").foregroundStyle(Palette.tint)
                                    Text(folder).foregroundStyle(.primary).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .listRowBackground(Palette.panel)
                        }
                        if listing.folders.isEmpty {
                            Text("No folders inside.")
                                .foregroundStyle(.secondary)
                                .listRowBackground(Palette.panel)
                        }
                    }
                    .scrollContentBackground(.hidden)
                } else {
                    LoadingView("Loading the folders…")
                }
            }
            .background(Palette.canvas.ignoresSafeArea())
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        link.browse(nil)
                    } label: {
                        Image(systemName: "house")
                    }
                    .accessibilityLabel("Home folder")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let listing {
                    PickHere(link: link, path: listing.path, name: name) {
                        onPick(listing.path)
                        dismiss()
                    }
                }
            }
            .onAppear { if link.listing == nil { link.browse(nil) } }
            // The alert on the main screen cannot appear over this sheet, so
            // a folder that cannot be opened is reported here.
            .tellsMessages()
        }
    }
}

/// Picks the folder being looked at, or keeps it in the list.
private struct PickHere: View {
    @ObservedObject var link: MacLink
    let path: String
    let name: String
    let onPick: () -> Void

    private var isListed: Bool { link.folders.contains(path) }

    var body: some View {
        HStack(spacing: 12) {
            Button(isListed ? "In Your Folders" : "Add to Folders") { link.addFolder(path) }
                .font(.footnote.weight(.semibold))
                .disabled(isListed)
            Spacer(minLength: 0)
            Button("Use \(name)", action: onPick)
                .font(.headline)
                .lineLimit(1)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("folder-use")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Palette.panel)
        .overlay(alignment: .top) { Palette.hairline.frame(height: 1) }
    }
}
