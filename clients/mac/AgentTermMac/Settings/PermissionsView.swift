import AVFoundation
import AgentTermProtocol
import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// What macOS lets the programs in AgentTerm's sessions do.
///
/// macOS holds a terminal responsible for everything run inside it, so a
/// permission an agent needs is a permission of AgentTerm. Some of them macOS
/// asks about by itself the first time they are used. Others are never
/// asked: they have to be asked for here, or switched on in System Settings.
enum Permission: String, CaseIterable, Identifiable {
    /// The app's own notifications of what agents say (#180): first, as
    /// the onboarding asks for it up front.
    case notifications
    case accessibility
    case screenRecording
    case automation
    case fullDiskAccess
    /// Single protected folders, which macOS lists app by app since 27.3.
    case filesAndFolders
    case microphone
    case camera

    var id: String { rawValue }

    /// Those this macOS has.
    static var listed: [Permission] { allCases.filter { $0 != .filesAndFolders || AppControl.isPerApp } }

    var title: String {
        switch self {
        case .accessibility: return AppControl.name
        case .screenRecording: return "Screen & System Audio Recording"
        case .automation: return "Automation"
        case .fullDiskAccess: return "Full Disk Access"
        case .filesAndFolders: return "Files & Folders"
        case .microphone: return "Microphone"
        case .camera: return "Camera"
        case .notifications: return "Notifications"
        }
    }

    var symbol: String {
        switch self {
        // The accessibility figure is another pane's since 27.3.
        case .accessibility: return AppControl.isPerApp ? "macwindow.and.cursorarrow" : "accessibility"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .automation: return "gearshape.2"
        case .fullDiskAccess: return "internaldrive"
        case .filesAndFolders: return "folder"
        case .microphone: return "mic"
        case .camera: return "camera"
        case .notifications: return "bell.badge"
        }
    }

    /// What an agent uses it for.
    var purpose: String {
        switch self {
        case .accessibility:
            return "Lets an agent click, type and read what is on screen in other apps: computer use in Claude Code and Codex, the browser agent in Antigravity."
                + (AppControl.isPerApp ? " Let it control your entire Mac, or add single apps and choose Always or Ask First for each." : "")
        case .screenRecording: return "Lets an agent take screenshots, which is how it sees an app or a web page it is working on."
        case .automation: return "Lets an agent script another app, such as Chrome, Safari, Finder or Xcode. macOS asks once for each app the first time."
        case .fullDiskAccess:
            return "Lets agents read folders macOS protects, such as Mail, Messages and other apps' data. Most projects do not need it: Desktop, Documents and Downloads are asked about on their own."
        case .filesAndFolders:
            return "Lets agents read and change the protected folders you choose, such as Desktop and Documents, without the rest of the disk. macOS asks the first time a folder is used."
        case .microphone: return "Dictation: AgentTerm's own, and that of Claude Code and Antigravity."
        case .camera: return "Only when a program in a session uses the camera."
        case .notifications: return NoticeWords.permissionPurpose
        }
    }

    enum Status { case granted, someApps, notGranted, perApp, perFolder, notKnown }

    var status: Status {
        switch self {
        case .accessibility:
            return AppControl.status
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .notGranted
        case .automation:
            // Given per app that is scripted; there is no single answer.
            return .perApp
        case .filesAndFolders:
            // With the whole disk come its folders.
            return Permission.fullDiskAccess.status == .granted ? .granted : .perFolder
        case .fullDiskAccess:
            // There is no API for this one. A file only it opens tells.
            let probe = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
            return FileManager.default.isReadableFile(atPath: probe) ? .granted : .notGranted
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? .granted : .notGranted
        case .camera:
            return AVCaptureDevice.authorizationStatus(for: .video) == .authorized ? .granted : .notGranted
        case .notifications:
            switch MacNotifications.permission {
            case .authorized?, .provisional?: return .granted
            case nil: return .notKnown
            default: return .notGranted
            }
        }
    }

    /// The pane of System Settings where it is switched on.
    private var settingsURL: URL? {
        let pane: String
        switch self {
        case .accessibility: pane = "Privacy_Accessibility"
        case .screenRecording: pane = "Privacy_ScreenCapture"
        case .automation: pane = "Privacy_Automation"
        case .fullDiskAccess: pane = "Privacy_AllFiles"
        case .filesAndFolders: pane = "Privacy_FilesAndFolders"
        case .microphone: pane = "Privacy_Microphone"
        case .camera: pane = "Privacy_Camera"
        case .notifications:
            let id = Bundle.main.bundleIdentifier ?? ""
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }

    func openSettings() {
        if let settingsURL { NSWorkspace.shared.open(settingsURL) }
    }

    /// Asks macOS for it where macOS has a question to ask, and opens the
    /// right pane of System Settings where it has not.
    func request(then done: @escaping () -> Void) {
        switch self {
        case .accessibility:
            // Shows the system's own prompt, which leads to the pane.
            AppControl.ask()
            done()
        case .screenRecording:
            // Asks the first time; later it only answers, so the pane is opened too.
            if !CGRequestScreenCaptureAccess() { openSettings() }
            done()
        case .automation, .fullDiskAccess, .filesAndFolders:
            openSettings()
            done()
        case .microphone, .camera:
            let media: AVMediaType = self == .microphone ? .audio : .video
            if AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
                AVCaptureDevice.requestAccess(for: media) { _ in DispatchQueue.main.async(execute: done) }
            } else {
                openSettings()
                done()
            }
        case .notifications:
            // macOS asks once; after that only System Settings changes it.
            if MacNotifications.permission == .notDetermined {
                MacNotifications.askPermission(then: done)
            } else {
                openSettings()
                done()
            }
        }
    }
}

/// Leave to control other apps, which every macOS calls something else, and
/// which can be given for single apps since 27.3.
enum AppControl {
    /// Its pane's name in System Settings.
    static var name: String {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        if #available(macOS 27.0, *) { return "Device Control and Data Access" }
        return "Accessibility"
    }

    static var isPerApp: Bool { allApps != nil }

    static var status: Permission.Status {
        guard AXIsProcessTrusted() else { return .notGranted }
        // Since 27.3 that is also true with leave for a single app.
        guard let allApps else { return .granted }
        return AXIsProcessTrustedWithOptions(allApps as CFDictionary) ? .granted : .someApps
    }

    static func ask() {
        var options = allApps ?? [:]
        options[kAXTrustedCheckOptionPrompt.takeUnretainedValue()] = kCFBooleanTrue
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// Asks about every app rather than any; nil before macOS 27.3. Looked up
    /// by name, as the SDK that CI builds with does not have the two yet.
    private static let allApps: [CFString: CFTypeRef]? = {
        guard let target = constant("kAXTrustedCheckOptionTargetBundleIdentifier"), let all = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return [target: all]
    }()

    private static func constant(_ name: String) -> CFString? {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT, which Swift does not import
        return dlsym(everyImage, name)?.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee?.takeUnretainedValue()
    }
}

extension Permission {
    /// The color of its tile, as System Settings colors the same panes.
    var tint: Color {
        switch self {
        case .accessibility: return .blue
        case .screenRecording: return .red
        case .automation: return .gray
        case .fullDiskAccess: return .indigo
        case .filesAndFolders: return .cyan
        case .microphone: return .orange
        case .camera: return .green
        case .notifications: return .red
        }
    }
}

struct PermissionsView: View {
    /// Bumped to read every status again.
    @State private var refresh = 0
    private let poll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsHeader(
                symbol: "lock.shield.fill", tint: .blue, title: "Permissions",
                subtitle: "macOS treats what an agent does as done by \(AppChannel.current.appName). Allow what your agents need."
            )
            SettingsCard {
                ForEach(Permission.listed) { permission in
                    PermissionRow(permission: permission, refresh: refresh) { refresh += 1 }
                        .padding(.vertical, 9)
                    if permission != Permission.listed.last { Divider() }
                }
            }
            Label("\(AppControl.name), Screen Recording and Full Disk Access apply to sessions started after the app is reopened.", systemImage: "info.circle")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: 680, alignment: .top)
        .frame(maxWidth: .infinity)
        // The answer changes in System Settings, outside this app.
        .onReceive(poll) { _ in MacNotifications.readPermission { refresh += 1 } }
        .onAppear { MacNotifications.readPermission { refresh += 1 } }
    }
}

private struct PermissionRow: View {
    let permission: Permission
    // periphery:ignore - another value has the row read its permission again
    let refresh: Int
    let changed: () -> Void

    var body: some View {
        let status = permission.status
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: permission.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(permission.tint.gradient))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(permission.title).font(.system(size: 13, weight: .medium))
                    StatusPill(status: status)
                }
                Text(permission.purpose)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            switch status {
            case .granted:
                Button("Settings") { permission.openSettings() }
                    .controlSize(.regular)
            case .notGranted:
                Button("Allow") { permission.request(then: changed) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
            case .someApps, .perApp, .perFolder, .notKnown:
                Button("Settings") { status == .someApps ? permission.openSettings() : permission.request(then: changed) }
                    .controlSize(.regular)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StatusPill: View {
    let status: Permission.Status

    var body: some View {
        let (text, color): (String, Color) = {
            switch status {
            case .granted: return ("Allowed", .green)
            case .someApps: return ("Some apps", .orange)
            case .notGranted: return ("Not allowed", .secondary)
            case .perApp: return ("Asked per app", .secondary)
            case .perFolder: return ("Asked per folder", .secondary)
            case .notKnown: return ("Not known", .secondary)
            }
        }()
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.14)))
    }
}
