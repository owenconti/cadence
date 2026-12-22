# Cadence

A proof-of-concept native macOS music app built with SwiftUI and MusicKit, focused on playlists, artists, discovery and now playing.

## Run it

Tasks are in the `Makefile`; run `make` to list them.

```sh
make run      # build, install to /Applications and launch
make update   # rebuild and install; the running app offers Restart app
make check    # automated update + restart check on a throwaway copy
```

**Download:** [the latest release](https://github.com/owenconti/cadence/releases/latest) (the `.dmg`; drag Cadence to Applications). It's notarized, opens normally, and updates itself. Connect your Apple Music account (playback needs a subscription) or explore the demo library.

`make release BUMP=patch|minor|major NOTES=file` cuts a release, as Paseo Command does: checks, builds, signs with the Developer ID, notarizes (the `paseo-command-notary` keychain login) and staples the app and a disk image, writes the Sparkle appcast (signed with the keychain's EdDSA key), commits `Release v<version>`, pushes and publishes the GitHub release. `DRY_RUN=1` stops before committing.

The app installs to `/Applications/Cadence.app`, so it opens like any other app (Spotlight, Launchpad, the Dock). `make update` swaps a new build in underneath the running app without touching it. Within a few seconds the app shows **Update ready** in the sidebar. **Restart app** (in ⌘K, from the pill, or with ⌥⌘R) relaunches into the new build. The queue, current song, position and section carry across, so music resumes after a short pause.

The build signs with the first Developer ID (else Apple Development) identity in your keychain, as `com.owenconti.cadence`. The app always uses the Apple ID signed into macOS, and once access is granted it connects automatically.

**One-time setup:** in the Apple Developer portal, go to Identifiers, register the App ID `com.owenconti.cadence`, and enable **MusicKit** on the App Services tab. MusicKit only issues tokens to registered bundle IDs.

## iCloud

Cadence keeps its own data (not Apple Music's) in the user's private iCloud database, synced between their Mac, iPhone and iPad by `Services/CloudStore.swift` (`CKSyncEngine`, one record zone named "Cadence"). There's no sign-in: CloudKit uses the Apple ID the device is signed into. Features plug in as a `CloudRecordKind`. **My Playlists** (`Services/CadencePlaylists.swift`) is the first: Cadence's own playlists, one `Playlist` record each, holding songs by Apple Music catalog ID (or iCloud library ID for uploads) so they mean the same on every device. They can be made, copied from an Apple Music playlist (on the Mac the songs' catalog IDs come from the Apple Music API, as MusicKit only gives local IDs there), renamed, deleted, added to from any song menu, and have songs removed (any device) or reordered (iPhone and iPad). They can be grouped into **folders** (one `Folder` record each; a playlist names its folder in its own record's `folder` field): folders don't nest, open and close in place on My Playlists, take playlists dragged onto them (Mac and iPad) or moved with Move to Folder (the card's right-click or long-press menu, the playlist page's ⋯ menu, ⌘K), and deleting one keeps its playlists. A save iCloud refuses is retried by the next sync (Sync Now or launch). They're also on disk, so they work offline and with no iCloud; the demo library keeps its own on the device. `make artwork` (and so `make check`) also syncs from its audit copy and fails if iCloud can't be reached.

Only the user's own signed copies (`make update`, releases, TestFlight) use iCloud. `make update` embeds a Developer ID profile from `scripts/asc.py mac-profile`, and `make testflight` uses the App Store profile. Check copies, the simulator and the demo library leave it off. The signing scripts add the entitlement and an Info.plist key (`CadenceCloudContainer`) only when the profile includes the container. Until then, builds are signed exactly as before.

**One-time setup (done):** iCloud is enabled on the App ID `com.owenconti.cadence` through the API. The App Store Connect API can't create or assign containers, so in the Apple Developer portal:

1. Identifiers › the filter menu › iCloud Containers › +, and register `iCloud.com.owenconti.cadence`.
2. Identifiers › `com.owenconti.cadence` › iCloud › Configure: tick that container and save.

The next `make update` (within an hour) and `make testflight` then pick it up. New record types must exist in the container's Production schema before builds can save them (they all use Production). `Support/CloudKit/schema.ckdb` lists them; `make cloud-schema` imports it into Development with a saved CloudKit management token (`xcrun cktool save-token --type management`), then Schema › Deploy Schema Changes… in CloudKit Console makes it live. `make artwork` makes, renames, files in a throwaway folder and deletes a throwaway playlist through iCloud from its audit copy, and fails if any of it doesn't sync. Deployed for `Playlist` (with `folder`) and `Folder`. My Playlists' page has **Sync Now** (also in ⌘K) for syncing without leaving and coming back to the app.

## iPhone and iPad

`iOS/` is Cadence for iPhone and iPad, for Owen's own devices only: it's installed through TestFlight's internal testing and never goes to the App Store. It compiles the Mac app's models, services and components directly (Mac-only code is behind `#if os(macOS)`), plus phone screens in `iOS/Sources`: Discover, Playlists, Artists and Search tabs, playlist, album and artist pages, a mini player and full-screen Now Playing (swipe the artwork to change song). A full-width iPad gets the Mac's layout instead (`TabletShell`): in landscape the three columns, in portrait the sidebar and pages with the mini player; Search fills the page column in place of ⌘K. Narrow Split View sizes get the phone's. `iOS/project.yml` generates the Xcode project with XcodeGen (`brew install xcodegen`).

```sh
make testflight       # build and upload to TestFlight; the phone's TestFlight app installs it
make phone-snapshots  # screenshot every screen on the iPhone and iPad simulators (demo library) into build/phone/snapshots/{iphone,ipad}
make phone            # alternative: install directly on a plugged-in iPhone
```

**One-time setup for TestFlight:**

1. An App Store Connect API key (Users and Access › Integrations › App Store Connect API, App Manager access). Its `.p8` goes in `~/.appstoreconnect/private_keys/`, and its IDs in `~/.appstoreconnect/cadence.env` as `ASC_KEY_ID=…` and `ASC_ISSUER_ID=…`. With it, `scripts/asc.py signing` makes the App Store certificate (kept in its own keychain, `~/.appstoreconnect/cadence-signing.keychain-db`) and profile, and altool uploads. Signing also needs Apple's current WWDR G3 intermediate in the login keychain (Xcode normally installs it).
2. The app record in App Store Connect (Apps › + › New App: iOS, bundle ID `com.owenconti.cadence`). Apple's API can't create it.
3. An internal testing group with Owen in it (done: "Owen", with access to every build; `scripts/asc.py` talks to the App Store Connect API with the same key), and the TestFlight app on the phone.

**CarPlay:** `iOS/Sources/CarPlay.swift` gives the car Listen Now (Jump back in, Discover's shelves, Trending) and Playlists tabs, each opening songs with Play and Shuffle, and the system's Now Playing screen. Cars only show apps with the CarPlay audio entitlement (`iOS/CarPlay.entitlements`), which Apple has granted. Every build carries it, and `make testflight` signs with it; it needs CarPlay Audio ticked on the App ID (Identifiers › com.owenconti.cadence › Additional Capabilities), which the API can't do, and fails saying so if it isn't. The simulator's CarPlay window is I/O › External Displays › CarPlay.

Each upload's build number is the commit count, so every upload needs a new commit. TestFlight builds expire after 90 days. `make phone` instead needs the Apple ID in Xcode › Settings › Accounts, the phone plugged in and trusted, and Developer Mode on.

## Layout

| Area | What it does |
| --- | --- |
| Splash | Shown at launch while access is checked and the library loads, then fades into the app (Discover already filled in) or the connect screen |
| Sidebar | Discover / Playlists / Artists, pinned playlists, ⌘K launcher |
| Content | Discover (jump back in, recommendations, trending, new releases), playlist and album pages with in-list filtering, artist pages |
| Now panel | Artwork, scrubber, transport, and the Up Next queue. The artwork compacts on short windows so the queue keeps its space. Shuffled, songs you queue (Play Next, Add to Queue) play before the rest and stay queued when you pick another song or toggle shuffle; Up Next lists them first, then the rest in the order they'll play. Drag Up Next's songs to reorder them; remove one with its ✕ (on hover), its right-click or long-press menu (also Play Now, Move to Top), or a swipe on iPhone and iPad |
| Command palette | ⌘K searches songs, artists, albums and playlists, and runs every app action (navigation, playback, reload library, Restart app), all from the keyboard |

Shortcuts: Space play/pause · ⌘→ / ⌘← next/previous · ⌘S shuffle · ⌘R repeat (off, all, one) · ⌥⌘↑ / ⌥⌘↓ a beat per minute faster/slower · ⌘1–3 sections · ⌘[ back · ⌘K search · ⌘B hide sidebar · ⇧⌘F Now Playing · ⌘W close the window (music keeps playing) · ⌘0 or the Dock icon bring it back · ⌥⌘R restart app · Esc close. Drag the inner edge of the sidebar or the Now panel to resize it; double-click to reset. In ⌘K, ⌘↩ plays the selected song next and ⌥↩ adds it to the queue.

## Repeat

The repeat button next to Shuffle (everywhere the transport shows: the Now panel, Now Playing, iPhone and iPad), ⌘R, the Playback menu, ⌘K, and Control Center or the media keys cycle **Off → All → One**. All starts the queue over from its first song when the last one ends or on Next; shuffled, it plays the same shuffled order again. Up Next then lists the songs the queue starts over with under "Then from the start". Songs you queued play in their place first, then become part of the loop. One plays the current song again when it ends; Next still moves on (on the last song, back to the first) and leaves repeat on. The mode is kept on the device, across Restart app and quitting. Apple Music's player does the repeating (`ApplicationMusicPlayer.state.repeatMode`; the simulated engine copies it), so there's no gap; on iPhone and iPad, changing it from Control Center or CarPlay changes Cadence's too. `make check` runs each mode to a song's end on the simulated engine.

## Tempo

Now Playing shows the song's tempo in beats per minute, with − and + to slow it down or speed it up a beat per minute at a time (hold to keep going; click the tempo to go back to the original). The speed is kept for the song, so it plays that way every time, from any playlist, album or search. Apple Music's streams are protected, so `Services/TempoDetector.swift` measures the song's 30-second catalog preview instead (spectral-flux onsets, then autocorrelation with a prior around 120 BPM; plain AVFoundation and Accelerate, so the same on iPhone). On 17 well-known songs it got 15 within a beat, one at half tempo and one wrong. `Services/TempoStore.swift` keeps each song's tempo and speed under its catalog ID in `song-tempos.json` in Application Support, on each device (not iCloud yet). Songs with no catalog match (uploads) have no preview; they change speed in 2% steps. The speed is Apple Music's playback rate (0.5–2×), which the player re-applies on every song change. The demo library gives each song a made-up tempo, and `make check` speeds a song up and confirms only that song plays faster, including after quitting.

## Crossfade

On iPhone and iPad, the crossfade button in Now Playing (the Now panel's header on a full-width iPad) fades each song into the next over 3, 5, 8, 10 or 12 seconds, or turns it off. It's kept on the device. It uses the player transitions Apple added in iOS 18 (`ApplicationMusicPlayer.transition`), which the Mac's MusicKit doesn't have, so the Mac doesn't offer it.

## Other Versions

A song's ⋯ and right-click menus (and long-press on iPhone and iPad), the playing song's ⋯ in Now Playing (and a right-click on its artwork or title), the Playback menu and ⌘K open its **Other Versions** page: its clean version when it's explicit (or its explicit one when it's clean), then live, acoustic, remixed, demo and re-recorded takes by the same artist. `Services/SongVersions.swift` decides what counts. Candidates come from the other editions of the song's album (where Apple keeps clean and explicit editions, so the twin is reliably there) and a catalog search for its title and lead artist. One is the same song when its title matches once bracketed notes, a " - " suffix and featured artists are taken out, and it shares a lead artist, so covers are left out. Another copy of the same recording (same ISRC, or same title, rating and length) isn't listed again, and neither are DJ-mix excerpts or commentary tracks. A version counts as the clean or explicit twin only if it's the other rating, isn't a live, acoustic, remix or similar take, and is within 20 seconds of the song's length (or says it's a radio edit). Many songs have no clean version in Apple Music, and the page says so. `make artwork` requires HUMBLE. to find its twin on DAMN.'s other edition.

## Code map

- `Services/MusicProvider.swift`: the protocol the UI depends on
- `Services/CloudStore.swift`: Cadence's own data in the user's iCloud
- `Services/MusicKitProvider.swift`: live library and catalog (recently played, personal recommendations, charts, search)
- `Services/DemoProvider.swift`: offline catalog
- `Services/Player.swift`: the queue and what should play; commands reach the engine one at a time, in order
- `Services/TempoDetector.swift`, `Services/TempoStore.swift`: songs' measured tempos and the speed chosen for each
- `Services/SongVersions.swift`: which catalog songs are another version of a song (Other Versions)
- `Services/LiveEngine.swift`: what plays it: Apple Music (`MusicKitEngine`) or `SimulatedEngine` for the demo library, which `make check` also slows down or makes refuse songs
- `App/AppUpdate.swift`: notices a newer build on disk, and Restart app with its playback handoff
- `App/RunMode.swift`, `App/CheckHooks.swift`: throwaway copies for `make check` and `make snapshots`
- `App/ArtworkAudit.swift`: `make artwork`, which draws every artwork source from the real library and fails on any blank
- `Components/ArtworkSnapshot.swift`: draws library artwork into an image (Control Center, the audit)
- `Views/`, `Components/`: SwiftUI

**Duplicate Playlist** is in the playlist's ⋯ menu and the right-click or long-press menu on its card. On Mac, open a playlist and press ⌘D or find Duplicate in ⌘K. Choose a name to make an independent copy of all songs in their original order, even when the page is filtered. Apple Music playlists duplicate into your Apple Music library. My Playlists copies stay in the same folder. To bring an Apple Music playlist into Cadence instead, use **Copy to My Playlists**.

**Apple Music playlists:** New Playlist (⌘N, the Playlists page, ⌘K, or a song or album's Add to Playlist menu, which can start one with that song or album) works everywhere. Albums can also be added in full to any Apple Music playlist or My Playlists playlist from the album page, any album card's right-click or long-press menu, the File menu (Mac), or ⌘K (including ⇧↩ on an album in search results). On iPhone and iPad, playlists made in Cadence can also be renamed and have songs removed and reordered (⋯ on the playlist page). The Mac's MusicKit has no playlist editing, and the Apple Music API only creates playlists and adds songs. Cadence can't delete an Apple Music playlist. Cadence remembers which playlists it made (per device), since Apple only lets an app change those.

`make snapshots` captures every screen from a throwaway debug copy into `build/check/snapshots/`.

CarPlay playlists and albums show ten songs per page. Previous appears before
the songs and Next appears after them (when available), keeping every page
within 12 total rows. Play and Shuffle stay in the navigation
bar and operate on the complete collection. Selecting any song uses its original
index in the full playlist; paging never changes playback. Page changes replace
the current list without animation, reset scrolling to the top, and keep Back
returning directly to the playlist chooser. Empty collections show an explicit empty state.

`make carplay-check` tests page boundaries, forward/backward traversal, and the
12-row budget; it also runs as part of `make check`. A debug iOS build supports
`CADENCE_CARPLAY_PAGE_CHECKS=1` with `CADENCE_CHECK_DIR=/tmp/cadence-carplay` for
native-template and playback-handler regression checks, writing its report in
the simulator app's Documents folder.

For simulator verification, enable I/O › External Displays › CarPlay and open
Cadence › Playlists › All Songs (80 demo songs). Check first, middle and last
pages, Previous/Next in both directions, playback from a later page, Play,
Shuffle and Back. Compare the Listen Now route. The CarPlay log records page,
loaded/submitted/retained counts, runtime limits and the session restriction flag.

The older paging implementation could place More beyond row 12 (20 songs plus
actions/navigation). That is a verified row-budget defect, not proof that Owen's
car truncated it for that reason. Apple's [CarPlay Developer Guide](https://developer.apple.com/download/files/CarPlay-Developer-Guide.pdf),
“List template”, documents dynamic 12-item restrictions in some cars, but Owen's
restriction flag and exact route were not captured. Real-car behavior remains
a separate verification step; the standard Xcode display has no list-restriction
toggle, so a simulated row budget must not be described as a vehicle test.

CarPlay list symbols (Previous/Next, chart, and missing-artwork note) use
`UIImageAsset` light/dark variants at 1×, 2× and 3×. A contrasting badge keeps
the glyph legible on both normal and highlighted rows; real artwork bypasses
this helper. Template-only symbols were not sufficient because the native list
kept a white glyph on a pale selected row. The native debug page checks also
inspect the adaptive image pixels and verify colored artwork is preserved.
Light/dark image-variant tests are not light-host visual validation: the latter
still requires a supported CarPlay Simulator with a physical USB iPhone (Xcode
27 Device Hub, or the standalone app for older Xcode), or a real head unit.
The prior audit did not reproduce populated system Now Playing metadata or a
settled collection-error caption; neither system view nor error handling is
changed by this symbol fix. Global `UIUserInterfaceStyle` is also unchanged.

## Apple Watch

The embedded `CadenceWatch` target (watchOS 10+) mirrors the phone's shared
`Player` through WatchConnectivity. Controls reach the same serialized queue;
there is no second player, artwork, or watch MusicKit authorization. Keep Cadence
running on the paired iPhone. Offline controls are disabled and the last state
remains visible. Crown volume is omitted: public iOS APIs do not offer arbitrary
remote system volume control.

`make watch` builds the simulator target and `make check` includes it (and thus
macOS release checks do too). TestFlight archives embed the watch app and sign it
before the phone. Explicit App ID `com.owenconti.cadence.watchkitapp` is registered
under team HBLWB8LVKC in Apple Developer Identifiers, with no extra capabilities.
Existing phone identifiers and entitlements are unchanged. Xcode needs the watchOS
platform and simulator runtime installed.

`scripts/watch.sh snapshots` captures the Now Playing fixture (`--snapshot`)
on 41mm and 49mm simulators into `build/watch/snapshots/{small,large}.png`.
These show the disconnected state with the last received track; pairing and
transport should also be verified on Owen's physical watch before distribution.
