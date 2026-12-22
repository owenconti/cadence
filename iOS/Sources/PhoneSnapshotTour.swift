#if DEBUG
import SwiftUI
import UIKit

/// Development aid, the phone's `make snapshots`: `CADENCE_SNAPSHOTS=/some/dir`
/// walks through the main screens on the demo library and writes a PNG of the
/// screen for each, then quits. `make phone-snapshots` runs it in the simulator.
@MainActor
enum PhoneSnapshotTour {
    static func runIfRequested(_ model: AppModel) {
        guard let dir = ProcessInfo.processInfo.environment["CADENCE_SNAPSHOTS"] else { return }
        let out = URL(fileURLWithPath: dir)
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            @MainActor func shot(_ name: String, wait: Double = 1.2) async {
                try? await Task.sleep(for: .seconds(wait))
                capture(to: out.appendingPathComponent("\(name).png"))
            }

            // Kept across launches: start from off.
            model.player.setRepeat(.off)
            model.phase = .onboarding
            await shot("0-onboarding")
            model.startDemo()
            await shot("1-discover", wait: 2.2)

            let playlists = try? await model.provider.playlists()
            if let first = playlists?.first, let tracks = try? await model.provider.tracks(in: first) {
                model.play(tracks, startAt: 2, from: .playlist(first))
                model.player.seek(to: 48)
            }
            await shot("2-discover-playing", wait: 2)

            if let first = playlists?.first { model.navigate(.playlist(first)) }
            await shot("3-playlist")
            if let first = playlists?.first {
                model.playlistPrompt = .duplicate(first)
                await shot("3a-duplicate-playlist")
                model.playlistPrompt = nil
            }

            model.select(.playlists)
            await shot("4-playlists")
            model.playlistPrompt = .create(with: nil)
            await shot("4a-new-playlist")
            model.playlistPrompt = nil

            // A playlist made in Cadence: Rename and Edit Songs under ⋯.
            if let first = playlists?.first, let tracks = try? await model.provider.tracks(in: first), tracks.count > 6 {
                model.createPlaylist(named: "Road Trip", with: .track(tracks[0]))
                try? await Task.sleep(for: .seconds(1))
                if let made = model.playlists.first(where: { $0.name == "Road Trip" }) {
                    for track in tracks[1...5] {
                        model.add(track, to: made)
                        try? await Task.sleep(for: .seconds(0.3))
                    }
                    model.navigate(.playlist(made))
                    await shot("4b-made-playlist", wait: 1.5)
                    model.editingPlaylistID = made.id
                    await shot("4c-edit-songs")
                    model.editingPlaylistID = nil
                }
            }

            // My Playlists: a copy of a demo playlist.
            model.mine.removeAll()
            model.mine.folderRecords.removeAll()
            if let first = playlists?.first {
                model.navigate(.playlist(first))
                await model.copyToMine(first).value
                await shot("4d-my-playlist-copy", wait: 1.5)
            }
            model.select(.mine)
            await shot("4e-my-playlists")
            // Folders: one holding the copy, one empty, and a playlist in none.
            if let copy = model.myPlaylists.first, let second = playlists?.dropFirst().first {
                await model.copyToMine(second).value
                model.select(.mine)
                model.createFolder(named: "Road Trips", moving: copy)
                model.createFolder(named: "Workouts")
                await shot("4f-my-playlists-folders", wait: 1.0)
            }

            model.select(.artists)
            await shot("5-artists")
            if let artist = try? await model.provider.artists().first {
                model.navigate(.artist(artist))
                await shot("6-artist")
                if let album = try? await model.provider.detail(for: artist).albums.first {
                    model.navigate(.album(album))
                    await shot("6-album")
                }
            }
            // A song's other versions: an explicit one, then one with no clean twin.
            var explicitSong: TrackItem?
            for playlist in playlists ?? [] where explicitSong == nil {
                explicitSong = try? await model.provider.tracks(in: playlist).first(where: \.isExplicit)
            }
            if let explicitSong {
                model.navigate(.versions(explicitSong))
                await shot("6a-versions-explicit")
                model.navigate(.versions(DemoVersion.live.version(of: explicitSong)))
                await shot("6b-versions-live")
            }

            model.palette.present()
            await shot("7-search-empty")
            model.palette.query = "glass"
            // Loading rows must fit the screen, not push the page wider.
            await shot("7a-search-loading", wait: 0.1)
            await shot("8-search", wait: 1.5)
            model.palette.dismiss()

            model.select(.discover)
            model.toggleNowPlayingMode()
            await shot("9-now-playing")
            model.player.crossfade = 8
            await shot("9a-crossfade-on", wait: 0.6)
            model.player.crossfade = 0
            model.player.setRepeat(.all)
            await shot("9b-repeat-all", wait: 0.6)
            model.player.setRepeat(.one)
            await shot("9c-repeat-one", wait: 1.5)
            model.player.setRepeat(.off)
            // Other Versions from the player's ⋯ menu leaves it for the page.
            if let current = model.player.current {
                model.openVersions(of: current)
                await shot("9d-now-playing-other-versions")
            }

            // The iPad in landscape: the Mac's three columns. iPadOS won't let
            // an app rotate itself, so the layout is drawn in a window of
            // landscape size instead.
            if UIDevice.current.userInterfaceIdiom == .pad {
                model.select(.discover)
                await landscape("10-landscape-discover", model)
                if let first = playlists?.first { model.navigate(.playlist(first)) }
                await landscape("11-landscape-playlist", model)
                model.palette.present()
                model.palette.query = "glass"
                await landscape("12-landscape-search", model, wait: 1.6)
                model.palette.dismiss()
                // Repeat All near the end: Up Next goes on with the songs it
                // starts over with.
                model.player.setRepeat(.all)
                model.player.jump(toQueueIndex: max(model.player.queue.count - 3, 0))
                await landscape("13-landscape-repeat-all", model)
                model.player.setRepeat(.off)
            }
            @MainActor func landscape(_ name: String, _ model: AppModel, wait: Double = 1.2) async {
                guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 1210, height: 834)
                let root = ZStack { AmbientBackground(); TabletShell() }
                    .environment(model)
                    .preferredColorScheme(.dark)
                window.rootViewController = UIHostingController(rootView: root)
                window.isHidden = false
                try? await Task.sleep(for: .seconds(wait))
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try? image.pngData()?.write(to: out.appendingPathComponent("\(name).png"))
                window.isHidden = true
            }
            FileManager.default.createFile(atPath: out.appendingPathComponent(".done").path, contents: nil)
            exit(0)
        }
    }

    private static func capture(to url: URL) {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: url)
    }
}
#endif
