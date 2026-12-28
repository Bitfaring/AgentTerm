import AgentTermClient
import AgentTermProtocol
import AppKit
import SwiftUI

/// The folders in the sidebar.
extension AppModel {
    func addFolder() {
        if isRemote {
            browseListing = nil
            showBrowseFolders = true
            browse(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose project folders to work in"
        guard panel.runModal() == .OK else { return }
        // The host owns the list, so other devices see the same folders.
        for url in panel.urls { connection?.send(.addFolder(path: url.path)) }
        if let first = panel.urls.first { pendingFolderSelection = first.standardizedFileURL.path }
    }

    func remove(_ folder: Folder) {
        connection?.send(.removeFolder(path: folder.path))
    }

    /// Adds folders dropped on the list, from the Finder for one.
    func addFolders(_ urls: [URL]) {
        // What is dropped is on this Mac's disk, not on the one on screen.
        guard !isRemote else { return }
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        for url in folders { connection?.send(.addFolder(path: url.path)) }
        if let first = folders.first { pendingFolderSelection = first.standardizedFileURL.path }
    }

    /// Puts a folder just before another in the list, or last. The host
    /// owns the list, so the phones show the same order.
    func moveFolder(_ path: String, before target: String?) {
        guard path != target else { return }
        connection?.send(.moveFolder(path: path, before: target))
    }

    /// Moves a folder one place up (-1) or down (+1).
    func moveFolder(_ folder: Folder, by offset: Int) {
        guard let index = folders.firstIndex(of: folder), folders.indices.contains(index + offset) else { return }
        // Down: before the one after the next, or last.
        let target = offset < 0 ? folders[index - 1].path : (folders.indices.contains(index + 2) ? folders[index + 2].path : nil)
        moveFolder(folder.path, before: target)
    }

    /// Earlier builds kept the folder list in this app's preferences. Hand
    /// those folders to the host once.
    func migrateLocalFolders(known: [String]) {
        if let pending = pendingFolderSelection, known.contains(pending) {
            pendingFolderSelection = nil
            selectedFolder = pending
        }
        guard let saved = UserDefaults.standard.stringArray(forKey: foldersKey) else { return }
        UserDefaults.standard.removeObject(forKey: foldersKey)
        for path in saved where !known.contains(path) { connection?.send(.addFolder(path: path)) }
    }
}
