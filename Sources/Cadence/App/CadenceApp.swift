import AppKit
import SwiftUI

@main
struct CadenceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    init() {
        // Always open the main window. Saved window state can come back with no
        // window at all, and Restart app carries the window's frame itself.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        WindowGroup("Cadence", id: "main") {
            RootView()
                .environment(model)
            #if DEBUG
                .onAppear { SnapshotTour.runIfRequested(model) }
            #endif
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1380, height: 880)
        .commands {
            // Each menu's items are a view of their own, so SwiftUI refreshes
            // their titles. Items aren't disabled by state: AppKit can match a
            // shortcut against a menu that hasn't refreshed yet (a disabled
            // Now Playing ignored ⇧⌘F while music played), and every action
            // here is harmless when there's nothing to do.
            CommandGroup(replacing: .newItem) { FileMenuItems(model: model) }
            CommandGroup(before: .windowList) { WindowMenuItems() }
            CommandGroup(after: .appInfo) { AppMenuItems(model: model) }
            CommandGroup(replacing: .sidebar) { ViewMenuItems(model: model) }
            CommandMenu("Go") { GoMenuItems(model: model) }
            CommandMenu("Playback") { PlaybackMenuItems(model: model) }
        }
    }
}

/// ⌘N makes a playlist, ⇧⌘N one in My Playlists, ⌥⇧⌘N a folder there. ⌘W closes the window; the app keeps running, and playing.
private struct FileMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("New Playlist…") { if model.phase == .ready { model.playlistPrompt = .create(with: nil) } }
            .keyboardShortcut("n")
        Button("New Playlist in My Playlists…") { if model.phase == .ready { model.playlistPrompt = .createMine(with: nil) } }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        Button("New Folder in My Playlists…") { if model.phase == .ready { model.playlistPrompt = .createFolder(moving: nil) } }
            .keyboardShortcut("n", modifiers: [.command, .option, .shift])
        if model.phase == .ready, !model.nowPlayingMode {
            switch model.route {
            case .playlist(let playlist):
                Button("Duplicate Playlist…") { model.playlistPrompt = .duplicate(model.fresh(playlist)) }
                    .keyboardShortcut("d")
            case .album(let album):
                Menu("Add Album to Playlist") {
                    AddToPlaylistMenuItems(model: model, seed: .album(album))
                }
            default:
                EmptyView()
            }
        }
        Divider()
        Button("Close Window") { NSApp.appWindow?.performClose(nil) }
            .keyboardShortcut("w")
    }
}

/// ⌘0 brings the window back (or to the front), as in Music. Clicking the
/// Dock icon does too.
private struct WindowMenuItems: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Cadence") { CadenceWindow.show(openWindow) }
            .keyboardShortcut("0")
        Divider()
    }
}

/// The one main window.
@MainActor
enum CadenceWindow {
    /// Fronts the window, or opens it again if it was closed.
    static func show(_ openWindow: OpenWindowAction) {
        if let window = NSApp.appWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        // A check copy stays in the background, out of the user's way.
        if RunMode.current != .check { NSApp.activate() }
    }
}

private struct AppMenuItems: View {
    let model: AppModel

    var body: some View {
        Button(model.update.isReady ? "Restart to Update" : "Restart Cadence") { model.restartApp() }
            .keyboardShortcut("r", modifiers: [.command, .option])
        if let updater = Updater.shared {
            Button("Check for Updates…") { updater.checkNow() }
        }
    }
}

private struct ViewMenuItems: View {
    let model: AppModel

    var body: some View {
        Button(model.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { model.toggleSidebar() }
            .keyboardShortcut("b")
        Button(model.nowPlayingMode ? "Leave Now Playing" : "Now Playing") { model.toggleNowPlayingMode() }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        Button("Reset Panel Widths") { model.resetPanelWidths() }
        Divider()
    }
}

private struct GoMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Search…") { model.palette.present() }
            .keyboardShortcut("k")
        Divider()
        ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element) { i, section in
            Button(section.title) { model.select(section) }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
        }
        Button("Back") { model.back() }
            .keyboardShortcut("[")
    }
}

private struct PlaybackMenuItems: View {
    let model: AppModel

    var body: some View {
        Button(model.player.isPlaying ? "Pause" : "Play") { model.player.toggle() }
            .keyboardShortcut(.return, modifiers: .command)
        Button("Next Track") { model.player.next() }
            .keyboardShortcut(.rightArrow)
        Button("Previous Track") { model.player.previous() }
            .keyboardShortcut(.leftArrow)
        Divider()
        Button("Faster") { model.nudgeTempo(by: 1) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(model.player.current == nil)
        Button("Slower") { model.nudgeTempo(by: -1) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(model.player.current == nil)
        Button("Original Tempo") { model.resetTempo() }
            .disabled(model.player.current.map { !model.tempo.isAdjusted($0) } ?? true)
        if let track = model.player.current {
            Button(track.isExplicit ? "Clean & Other Versions of Current Song" : "Other Versions of Current Song") {
                model.openVersions(of: track)
            }
            Menu("Add Current Song to Playlist") {
                AddToPlaylistMenuItems(model: model, seed: .track(track))
            }
        }
        Divider()
        Toggle("Shuffle", isOn: Binding(get: { model.player.isShuffled }, set: { model.player.setShuffle($0) }))
            .keyboardShortcut("s")
        // ⌘R steps through the modes (off, all, one), as the Now panel's
        // repeat button does; titled with the mode it goes to, as in ⌘K.
        Button(model.player.repeatMode.next.menuTitle) { model.player.cycleRepeat() }
            .keyboardShortcut("r")
        Picker("Repeat", selection: Binding(get: { model.player.repeatMode }, set: { model.player.setRepeat($0) })) {
            ForEach(Player.RepeatMode.allCases, id: \.self) { mode in
                Text(mode.title.replacingOccurrences(of: "Repeat ", with: "")).tag(mode)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable rather than a bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// Closing the window (⌘W) leaves the app running and the music playing;
    /// the Dock icon or ⌘0 brings the window back, ⌘Q quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
