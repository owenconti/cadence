#if os(macOS)
import AppKit
#else
import UIKit
#endif
import MusicKit
import Observation
import os
import SwiftUI

/// A short message over the page, such as a song added to a playlist.
struct Toast: Equatable {
    let id = UUID()
    var text: String
    var symbol: String
}

/// What a playlist addition or new playlist starts with: a song or an album.
enum PlaylistSeed: Equatable {
    case track(TrackItem)
    case album(AlbumItem, tracks: [TrackItem]? = nil)

    var id: String {
        switch self {
        case .track(let track): "track:\(track.id)"
        case .album(let album, _): "album:\(album.id)"
        }
    }

    var title: String {
        switch self {
        case .track(let track): track.title
        case .album(let album, _): album.title
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// Asks for a playlist's name: a new one (holding a song or album, if given),
/// in Apple Music or My Playlists, or a new name for one Cadence can rename. Or
/// whether to delete one of My Playlists. Or the same for a folder in My
/// Playlists (a new one can take a playlist straight in).
enum PlaylistPrompt: Identifiable, Equatable {
    case create(with: PlaylistSeed?)
    case createMine(with: PlaylistSeed?)
    case duplicate(PlaylistItem)
    case rename(PlaylistItem)
    case delete(PlaylistItem)
    case createFolder(moving: PlaylistItem?)
    case renameFolder(PlaylistFolder)
    case deleteFolder(PlaylistFolder)

    var id: String {
        switch self {
        case .create(let seed): "create:\(seed?.id ?? "")"
        case .createMine(let seed): "create-mine:\(seed?.id ?? "")"
        case .duplicate(let playlist): "duplicate:\(playlist.id)"
        case .rename(let playlist): "rename:\(playlist.id)"
        case .delete(let playlist): "delete:\(playlist.id)"
        case .createFolder(let playlist): "create-folder:\(playlist?.id ?? "")"
        case .renameFolder(let folder): "rename-folder:\(folder.id)"
        case .deleteFolder(let folder): "delete-folder:\(folder.id)"
        }
    }
}

enum AccessState: Equatable {
    case idle
    case connecting
    /// The user said no to the macOS prompt; only System Settings can undo it.
    case denied
    /// Blocked by Screen Time or a device management profile.
    case restricted
    case failed(String)
}

@MainActor
@Observable
final class AppModel {
    enum Phase { case launching, onboarding, ready }

    var phase: Phase = .launching
    /// What the splash says while launching.
    private(set) var launchStatus = "Starting…"
    private(set) var provider: any MusicProvider = DemoProvider()
    /// Bumped whenever the provider changes so views reload their data.
    private(set) var providerGeneration = 0
    let player = Player()
    let palette = PaletteModel()
    /// Each song's tempo and the speed the user chose for it.
    let tempo = TempoStore()
    /// Cadence's own data in the user's iCloud; on for Apple Music in the
    /// user's own signed copy only.
    let cloud = CloudStore()
    #if os(macOS)
    let update = AppUpdate()
    #endif
    /// What's playing, on disk so it survives quitting, crashes and restarts.
    @ObservationIgnored private let playbackStore = PlaybackStore()
    @ObservationIgnored private var saveTimer: Timer?
    /// Media keys and Control Center; only the user's own copy takes them.
    @ObservationIgnored private var nowPlaying: NowPlaying?

    var section: SidebarSection = .discover
    /// The Playlists page's sort, here so ⌘K can set it too.
    var playlistSort: PlaylistSort = .recent
    /// The open artist page shows all its popular songs, not just five.
    var showAllPopular = false
    /// How many popular songs the open artist page has (0 until loaded).
    var popularSongCount = 0
    /// ⌘B. Kept across launches.
    var sidebarHidden = UserDefaults.standard.bool(forKey: AppModel.sidebarHiddenKey) {
        didSet { UserDefaults.standard.set(sidebarHidden, forKey: Self.sidebarHiddenKey) }
    }
    /// Panel widths, dragged by their inner edges. Kept across launches.
    var sidebarWidth = AppModel.savedWidth(AppModel.sidebarWidthKey, default: 232) {
        didSet { UserDefaults.standard.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey) }
    }
    var nowPanelWidth = AppModel.savedWidth(AppModel.nowPanelWidthKey, default: 340) {
        didSet { UserDefaults.standard.set(Double(nowPanelWidth), forKey: Self.nowPanelWidthKey) }
    }
    /// The full-window Now Playing view (⌘⇧F); only while something plays.
    var nowPlayingMode = false
    private(set) var stack: [Route] = []
    var playlists: [PlaylistItem] = []
    /// False until the current source's playlists have arrived.
    private(set) var playlistsLoaded = false
    /// Song counts by playlist ID. Apple Music doesn't include them, so
    /// they're counted in the background and kept for the next launch.
    private(set) var playlistSizes = UserDefaults.standard.dictionary(forKey: AppModel.sizesKey) as? [String: Int] ?? [:]
    /// When each playlist was last played from Cadence. Apple Music gives
    /// library playlists no dates.
    private(set) var playlistPlayedAt = UserDefaults.standard.dictionary(forKey: AppModel.playedKey) as? [String: Date] ?? [:]
    /// When Cadence last made, added to or edited each Apple Music playlist,
    /// since the library is slow to update (or never gives) its own date.
    private(set) var playlistChangedAt = UserDefaults.standard.dictionary(forKey: AppModel.changedKey) as? [String: Date] ?? [:]
    /// Names of playlists Apple Music lists as recently played, newest first.
    private(set) var recentPlaylistNames: [String] = []
    /// Covers made from each playlist's songs (`ArtworkSource.mosaic`), by
    /// playlist ID; built with the song counts, once a launch.
    private(set) var playlistMosaics: [String: ArtworkSource] = [:]
    /// Playlists whose songs couldn't be counted; Largest puts them last.
    private(set) var uncountedPlaylists: Set<String> = []
    /// The playlists songs can be added to (the user's own), by ID.
    private(set) var editablePlaylistIDs: Set<String> = []
    /// How many times songs were added to each playlist, by ID, so an open
    /// playlist page reloads to show them.
    private(set) var playlistEdits: [String: Int] = [:]
    /// The name or confirmation being asked for, if any.
    var playlistPrompt: PlaylistPrompt?
    /// Reserve names while Apple Music creates a playlist and syncs it back.
    private var pendingPlaylistNames: Set<String> = []
    /// The playlist whose songs are being removed and reordered (iPhone and iPad).
    var editingPlaylistID: String?
    /// Playlists made in Cadence, by ID. Apple Music only lets an app rename
    /// or change the songs of playlists it made.
    private(set) var createdPlaylistIDs = Set(UserDefaults.standard.stringArray(forKey: AppModel.createdKey) ?? []) {
        didSet { UserDefaults.standard.set(Array(createdPlaylistIDs), forKey: Self.createdKey) }
    }
    /// My Playlists: Apple Music's synced through iCloud, the demo library's
    /// on this device only.
    @ObservationIgnored let liveMine = CadencePlaylists(name: "my-playlists")
    @ObservationIgnored private let demoMine = CadencePlaylists(name: "my-playlists-demo")
    var mine: CadencePlaylists { provider.isLive ? liveMine : demoMine }
    /// My Playlists, newest change first.
    var myPlaylists: [PlaylistItem] { mine.all.map(\.item) }
    /// My Playlists' folders, A–Z.
    var myFolders: [PlaylistFolder] { mine.folders }
    /// Folders shown closed on My Playlists, by ID (this device only).
    var collapsedFolders = Set(UserDefaults.standard.stringArray(forKey: AppModel.collapsedFoldersKey) ?? []) {
        didSet { UserDefaults.standard.set(Array(collapsedFolders), forKey: Self.collapsedFoldersKey) }
    }
    /// My Playlists' songs as last looked up, with the references they're for.
    @ObservationIgnored private var resolvedMine: [String: (refs: [SongRef], tracks: [TrackItem])] = [:]
    /// Songs just saved to a playlist, shown until Apple Music's library
    /// lists them, so the page doesn't flick back to the old order.
    @ObservationIgnored private var savedTracks: [String: [TrackItem]] = [:]
    /// A short confirmation (or problem) shown over the page for a few seconds.
    private(set) var toast: Toast?
    @ObservationIgnored private var toastClear: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?
    @ObservationIgnored private var countedSizes = false
    /// Discover's feed, loaded behind the splash and kept until the library reloads.
    var discoverFeed: DiscoverFeed?
    var access: AccessState = .idle
    /// Nil until known; only meaningful when connected to Apple Music.
    var canPlayCatalog: Bool?

    #if os(macOS)
    @ObservationIgnored private var keyMonitor: Any?
    /// Playback and place carried over from the copy that restarted into this one.
    @ObservationIgnored private var handoff: Handoff?
    #endif
    @ObservationIgnored private var preloading = false
    /// Bumped by every switch of library (connecting, the demo), so a slow
    /// one finishing late can't undo a newer choice.
    @ObservationIgnored private var sourceGeneration = 0
    /// Counts moves between pages, so a slow lookup can tell it's been passed by.
    @ObservationIgnored private var navigationMoves = 0
    /// Counts playlist refreshes; only the latest one's result is used.
    @ObservationIgnored private var playlistRefreshes = 0
    private static let sourceKey = "cadence.source"
    private static let sizesKey = "cadence.playlistSizes"
    private static let createdKey = "cadence.createdPlaylists"
    private static let collapsedFoldersKey = "cadence.collapsedFolders"
    private static let sidebarHiddenKey = "cadence.sidebarHidden"
    private static let sidebarWidthKey = "cadence.sidebarWidth"
    private static let nowPanelWidthKey = "cadence.nowPanelWidth"

    private static func savedWidth(_ key: String, default value: CGFloat) -> CGFloat {
        let saved = UserDefaults.standard.double(forKey: key)
        return saved > 0 ? saved : value
    }
    private static let playedKey = "cadence.playlistPlayedAt"
    private static let changedKey = "cadence.playlistChangedAt"
    private static let log = Logger(subsystem: "com.owenconti.cadence", category: "app")

    var route: Route { stack.last ?? section.route }

    init() {
        player.rateFor = { [tempo] track in tempo.rate(for: track) }
        player.onSongChange = { [tempo] track, next in
            tempo.prepare(track)
            if let next { tempo.prepare(next) }
        }
        tempo.onChange = { [player] in player.applyRate() }
        liveMine.cloud = cloud
        cloud.register(liveMine)
        cloud.register(liveMine.folderRecords)
        #if os(macOS)
        if ArtworkAudit.runIfRequested() { return }
        installKeyMonitor()
        CheckHooks.install(self)
        #endif
        // The snapshot tour moves between screens itself.
        if RunMode.current == .normal { nowPlaying = NowPlaying(player: player) }
        guard RunMode.current != .snapshots else {
            phase = .onboarding
            return
        }
        saveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.savePlayback() }
        }
        #if os(macOS)
        handoff = Handoff.take()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.savePlayback(force: true) }
        }
        // Other devices' edits, when coming back to the app.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncCloud() }
        }
        if let frame = handoff?.windowFrame {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                NSApp.appWindow?.setFrame(frame, display: true)
            }
        }
        #else
        // iOS suspends a backgrounded app without warning, so save on the way out.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.savePlayback(force: true) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncCloud() }
        }
        #endif
        // Check copies stay on the demo library, away from the user's music.
        if RunMode.current == .check {
            startDemo()
            return
        }
        Task { await launch() }
    }

    // MARK: Launch

    /// Behind the splash: check access, connect and preload, then show the app,
    /// or the connect screen when Apple Music isn't available yet.
    private func launch() async {
        let started = Date()
        var ready = false
        switch MusicAuthorization.currentStatus {
        case .authorized:
            // Apple Music always uses the Apple ID signed into macOS, so once
            // access has been granted there's nothing to ask.
            ready = await connectAppleMusic()
        case .denied:
            access = .denied
        case .restricted:
            access = .restricted
        default:
            if UserDefaults.standard.string(forKey: Self.sourceKey) == "demo" {
                await load(DemoProvider(), backend: .demo)
                ready = true
            }
        }
        await reveal(ready ? .ready : .onboarding, since: started)
    }

    /// Leaves the splash, after long enough that it reads as a splash rather
    /// than a flicker.
    private func reveal(_ next: Phase, since started: Date) async {
        let shown = Date().timeIntervalSince(started)
        if shown < 0.8 { try? await Task.sleep(for: .seconds(0.8 - shown)) }
        phase = next
    }

    // MARK: Source

    /// The connect screen's button: asks for access (macOS only prompts the
    /// first time), then loads the library behind the splash.
    func continueWithAppleMusic() {
        Task {
            let started = Date()
            if await connectAppleMusic() { await reveal(.ready, since: started) }
        }
    }

    func startDemo() {
        sourceGeneration += 1
        // A connection under way is abandoned; the connect screen starts fresh.
        access = .idle
        let generation = sourceGeneration
        Task {
            let started = Date()
            phase = .launching
            launchStatus = "Loading the demo library…"
            await load(DemoProvider(), backend: .demo, status: launchStatus)
            guard generation == sourceGeneration else { return }
            UserDefaults.standard.set("demo", forKey: Self.sourceKey)
            await reveal(.ready, since: started)
        }
    }

    /// Connects to Apple Music and loads the library. Returns whether the app
    /// can be shown; otherwise `access` says why not.
    private func connectAppleMusic() async -> Bool {
        sourceGeneration += 1
        let generation = sourceGeneration
        access = .connecting
        launchStatus = "Connecting to Apple Music…"

        let status = await MusicAuthorization.request()
        guard generation == sourceGeneration else { return false }
        switch status {
        case .authorized: break
        case .denied:
            access = .denied
            return false
        case .restricted:
            access = .restricted
            return false
        default:
            access = .idle
            return false
        }

        let provider = MusicKitProvider()
        let playlists: [PlaylistItem]
        do {
            playlists = try await provider.playlists()
        } catch {
            if generation == sourceGeneration { access = .failed(error.localizedDescription) }
            return false
        }
        guard generation == sourceGeneration else { return false }

        access = .idle
        phase = .launching
        await load(provider, backend: .musicKit, playlists: playlists)
        guard generation == sourceGeneration else { return false }
        UserDefaults.standard.set("musicKit", forKey: Self.sourceKey)
        Task { await watchSubscription() }
        if RunMode.current == .normal { cloud.start() }
        return true
    }

    /// Sends this device's changes to iCloud and fetches other devices'
    /// (on return to the app, and Sync Now).
    func syncCloud() {
        guard cloud.canSync else { return }
        Task { await cloud.sync() }
    }

    func openPrivacySettings() {
        #if os(macOS)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Media")!)
        #else
        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        #endif
    }

    func openSubscribePage() {
        let url = URL(string: "https://www.apple.com/apple-music/")!
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    private func watchSubscription() async {
        for await subscription in MusicSubscription.subscriptionUpdates {
            canPlayCatalog = subscription.canPlayCatalogContent
        }
    }

    /// Switches to `provider` and loads what the first screen needs, so the app
    /// opens filled in. Stops waiting after a few seconds on a slow connection;
    /// whatever is still loading fills in once the app is showing.
    private func load(_ provider: any MusicProvider, backend: Player.Backend, playlists: [PlaylistItem]? = nil,
                      status: String = "Loading your library…") async {
        launchStatus = status
        player.stop()
        canPlayCatalog = nil
        player.backend = backend
        resetPlaylistCounts()
        self.provider = provider
        tempo.provider = provider
        providerGeneration += 1
        discoverFeed = nil
        stack = []
        section = .discover
        #if os(macOS)
        let handoff = self.handoff
        self.handoff = nil
        if let section = handoff.flatMap({ SidebarSection(rawValue: $0.section) }) { self.section = section }
        let keepPlaying = handoff?.keepPlaying ?? false
        #else
        let keepPlaying = false
        #endif
        Task { await restorePlayback(keepPlaying: keepPlaying) }

        if playlists == nil {
            self.playlists = []
            playlistsLoaded = false
        }
        preloading = true
        Task {
            async let feed = try? await provider.discover()
            let loaded: [PlaylistItem]
            if let playlists {
                loaded = playlists
            } else {
                loaded = (try? await provider.playlists()) ?? []
            }
            // Another library took over while this one loaded.
            guard self.provider === provider else { return }
            self.playlists = loaded
            self.playlistsLoaded = true
            let feedValue = await feed
            guard self.provider === provider else { return }
            if self.discoverFeed == nil { self.discoverFeed = feedValue }
            self.preloading = false
            await self.loadPlaylistOrder()
        }
        let deadline = Date().addingTimeInterval(8)
        while preloading, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Discover's feed, if it isn't loaded. Dropped if the library changed or
    /// was reloaded meanwhile (a newer load is on its way).
    func loadDiscover() async throws {
        let generation = providerGeneration, provider = self.provider
        let feed = try await provider.discover()
        guard !Task.isCancelled, generation == providerGeneration, provider === self.provider else { return }
        discoverFeed = feed
    }

    /// Reloads every page from the library, keeping where you are.
    func reloadLibrary() {
        discoverFeed = nil
        providerGeneration += 1
        Task { await refreshPlaylists(recount: true) }
    }

    #if os(macOS)
    // MARK: Restart

    /// Relaunches into the build on disk (newer, if `update.isReady`), carrying
    /// the queue and position across so music resumes after a brief pause.
    func restartApp() {
        // Restarting without what's playing on disk would lose it.
        guard savePlayback(force: true) || player.current == nil else {
            player.report("Couldn't save what's playing, so Cadence didn't restart. Check there's space on the disk.")
            return
        }
        update.relaunch(saving: Handoff(
            section: section.rawValue,
            windowFrame: NSApp.appWindow?.frame,
            keepPlaying: player.isPlaying
        ))
    }

    #endif

    @discardableResult
    func savePlayback(force: Bool = false) -> Bool {
        guard RunMode.current != .snapshots else { return true }
        return playbackStore.save(player, force: force)
    }

    /// Brings back what was playing when the app last ran: paused on a normal
    /// launch, still playing after Restart app.
    private func restorePlayback(keepPlaying: Bool) async {
        let provider = self.provider
        // Anything played meanwhile wins over what was saved.
        let revision = player.revision
        guard RunMode.current != .snapshots,
              let saved = await playbackStore.load(lookup: { ids in (try? await provider.tracks(withIDs: ids)) ?? [] }),
              self.provider === provider, player.revision == revision,
              saved.position.live == provider.isLive,
              let start = saved.position.index.flatMap({ saved.tracks.indices.contains($0) && saved.tracks[$0].id == saved.position.trackID ? $0 : nil })
                ?? saved.tracks.firstIndex(where: { $0.id == saved.position.trackID }) else { return }
        let playing = keepPlaying && saved.position.isPlaying
        let elapsed = playing ? Date().timeIntervalSince(saved.position.savedAt) : 0
        let byID = Dictionary(saved.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let unshuffled = saved.position.unshuffledIDs?.compactMap { byID[$0] }
        player.resume(saved.tracks, at: start, position: saved.position.position + elapsed, playing: playing,
                      shuffled: saved.position.shuffled ?? false, unshuffledPositions: saved.position.unshuffledPositions,
                      unshuffled: unshuffled, queuedPositions: saved.position.queuedPositions, from: saved.position.source)
        // Library artwork is a handle that only works in the session that
        // fetched it, so restored songs need theirs fetched again. The playing
        // song and what's next come first.
        guard let live = provider as? MusicKitProvider else { return }
        let ids = saved.tracks.map(\.id)
        let first = Array(ids[start...].prefix(12)) + ids[..<start].suffix(1)
        let rest = ids.filter { !first.contains($0) }
        var refreshed = 0
        for batch in [first, rest] {
            let artwork = await live.freshArtwork(for: batch)
            guard self.provider === provider else { return }
            player.refreshArtwork(artwork)
            refreshed += artwork.count
        }
        Self.log.info("refreshed artwork for \(refreshed, privacy: .public) of \(ids.count, privacy: .public) restored songs")
    }

    func refreshPlaylists(recount: Bool = false) async {
        let provider = self.provider
        playlistRefreshes += 1
        let refresh = playlistRefreshes
        if let fresh = try? await provider.playlists(), self.provider === provider, refresh == playlistRefreshes {
            playlists = fresh
            playlistsLoaded = true
        }
        await loadPlaylistOrder(recount: recount)
    }

    /// What the Recent and Largest sorts need, and which playlists can take songs.
    private func loadPlaylistOrder(recount: Bool = false) async {
        let provider = self.provider
        async let editable = provider.editablePlaylistIDs(in: playlists)
        let names = await provider.recentlyPlayedPlaylistNames()
        guard self.provider === provider else { return }
        recentPlaylistNames = names
        countPlaylistSizes(recount: recount)
        let ids = await editable
        guard self.provider === provider else { return }
        editablePlaylistIDs = ids
    }

    /// My Playlists, most recently changed first: any song can be added to them.
    var addableMine: [PlaylistItem] { byLastChange(myPlaylists) }

    /// The Apple Music playlists a song can be added to, most recently changed first.
    var addablePlaylists: [PlaylistItem] {
        byLastChange(playlists.filter { editablePlaylistIDs.contains($0.id) })
    }

    /// When a playlist last changed: its own date, or when Cadence last
    /// changed it, whichever is later.
    func lastChange(of playlist: PlaylistItem) -> Date? {
        [playlist.modifiedAt, playlistChangedAt[playlist.id]].compactMap { $0 }.max()
    }

    /// Most recently changed (added to, edited, made) first; ones with no
    /// known date last, A–Z.
    func byLastChange(_ list: [PlaylistItem]) -> [PlaylistItem] {
        let dated: [(playlist: PlaylistItem, date: Date)] = list.map { ($0, lastChange(of: $0) ?? .distantPast) }
        let sorted = dated.sorted { a, b in
            if a.date != b.date { return a.date > b.date }
            return a.playlist.name.localizedStandardCompare(b.playlist.name) == .orderedAscending
        }
        return sorted.map(\.playlist)
    }

    private func noteChanged(_ id: String) {
        playlistChangedAt[id] = Date()
        UserDefaults.standard.set(playlistChangedAt, forKey: Self.changedKey)
    }

    /// Adds a song or an entire album to the end of one of the user's playlists.
    func add(_ seed: PlaylistSeed, to playlist: PlaylistItem) {
        switch seed {
        case .track(let track): add(track, to: playlist)
        case .album(let album, let tracks): add(album, tracks: tracks, to: playlist)
        }
    }

    /// Adds a song to the end of one of the user's playlists, and says so.
    func add(_ track: TrackItem, to playlist: PlaylistItem) {
        let provider = self.provider
        if playlist.isCadence {
            Task {
                let refs = await provider.songRefs(for: [track], from: nil).filter { $0.catalogID != nil || $0.libraryID != nil }
                guard provider === self.provider, let stored = mine.playlist(id: playlist.id) else { return }
                guard !refs.isEmpty else {
                    show(Toast(text: "Couldn't find “\(track.title)” in Apple Music", symbol: "exclamationmark.triangle.fill"))
                    return
                }
                mine.append(refs, to: stored.id)
                mineChanged(stored.id)
                show(Toast(text: "Added “\(track.title)” to \(stored.name)", symbol: "checkmark.circle.fill"))
            }
            return
        }
        Task {
            do {
                try await provider.add(track, to: playlist)
            } catch {
                Self.log.error("couldn't add \(track.title, privacy: .public) to a playlist: \(error.localizedDescription, privacy: .public)")
                guard provider === self.provider else { return }
                show(Toast(text: "Couldn't add “\(track.title)” to \(playlist.name): \(error.localizedDescription)",
                           symbol: "exclamationmark.triangle.fill"))
                return
            }
            guard provider === self.provider else { return }
            show(Toast(text: "Added “\(track.title)” to \(playlist.name)", symbol: "checkmark.circle.fill"))
            await playlistChanged(playlist)
        }
    }

    /// Adds all songs of an album to the end of one of the user's playlists,
    /// in order, and says so.
    func add(_ album: AlbumItem, tracks: [TrackItem]? = nil, to playlist: PlaylistItem) {
        let provider = self.provider
        if playlist.isCadence {
            guard let target = mine.playlist(id: playlist.id) else { return }
            show(Toast(text: "Adding “\(album.title)” to \(target.name)…", symbol: "text.badge.plus"))
            Task {
                let songs: [TrackItem]
                do {
                    songs = if let tracks { tracks } else { try await provider.tracks(in: album) }
                } catch {
                    Self.log.error("couldn't load \(album.title, privacy: .public) to add to a playlist: \(error.localizedDescription, privacy: .public)")
                    guard provider === self.provider else { return }
                    show(Toast(text: "Couldn't add “\(album.title)” to \(target.name): \(error.localizedDescription)",
                               symbol: "exclamationmark.triangle.fill"))
                    return
                }
                guard provider === self.provider, let stored = mine.playlist(id: playlist.id) else { return }
                guard !songs.isEmpty else {
                    show(Toast(text: "“\(album.title)” has no songs to add", symbol: "exclamationmark.triangle.fill"))
                    return
                }
                let refs = await provider.songRefs(for: songs, from: nil)
                guard provider === self.provider, let stored = mine.playlist(id: playlist.id) else { return }
                let found = refs.filter { $0.catalogID != nil || $0.libraryID != nil }
                guard !found.isEmpty else {
                    show(Toast(text: "Couldn't find “\(album.title)” in Apple Music", symbol: "exclamationmark.triangle.fill"))
                    return
                }
                mine.append(found, to: stored.id)
                mineChanged(stored.id)
                let missing = refs.count - found.count
                show(missing == 0
                     ? Toast(text: "Added “\(album.title)” to \(stored.name)", symbol: "checkmark.circle.fill")
                     : Toast(text: "Added \(found.count) of \(refs.count) songs from “\(album.title)” to \(stored.name)",
                             symbol: "exclamationmark.triangle.fill"))
            }
            return
        }
        show(Toast(text: "Adding “\(album.title)” to \(playlist.name)…", symbol: "text.badge.plus"))
        Task {
            do {
                try await provider.add(album, tracks: tracks, to: playlist)
            } catch {
                Self.log.error("couldn't add \(album.title, privacy: .public) to a playlist: \(error.localizedDescription, privacy: .public)")
                guard provider === self.provider else { return }
                show(Toast(text: "Couldn't add “\(album.title)” to \(playlist.name): \(error.localizedDescription)",
                           symbol: "exclamationmark.triangle.fill"))
                return
            }
            guard provider === self.provider else { return }
            show(Toast(text: "Added “\(album.title)” to \(playlist.name)", symbol: "checkmark.circle.fill"))
            await playlistChanged(playlist)
        }
    }

    /// After songs are added, removed or moved: the open page, the song count
    /// and the cover catch up. Apple Music's library can take a few seconds
    /// to list the change, so it's looked at again shortly after.
    private func playlistChanged(_ playlist: PlaylistItem) async {
        if !playlist.isCadence { noteChanged(playlist.id) }
        let provider = self.provider
        let delays = provider.isLive ? [0, 4] : [0]
        for delay in delays {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard provider === self.provider else { return }
            if delay == delays.last { savedTracks[playlist.id] = nil }
            playlistEdits[playlist.id, default: 0] += 1
            guard let tracks = try? await provider.tracks(in: playlist), provider === self.provider else { continue }
            playlistMosaics[playlist.id] = ArtworkSource.mosaic(of: tracks)
            if playlist.trackCount == nil {
                playlistSizes[playlist.id] = tracks.count
                UserDefaults.standard.set(playlistSizes, forKey: Self.sizesKey)
            }
        }
        // The demo library counts its own songs.
        if !provider.isLive { await refreshPlaylists() }
    }

    /// A playlist's songs, for its page: what was just saved, until the
    /// library has caught up.
    func tracks(in playlist: PlaylistItem) async throws -> [TrackItem] {
        if playlist.isCadence { return await myTracks(in: playlist) }
        if let saved = savedTracks[playlist.id] { return saved }
        return try await provider.tracks(in: playlist)
    }

    // MARK: My Playlists

    /// One of My Playlists' songs, looked up (once, until it changes).
    private func myTracks(in playlist: PlaylistItem) async -> [TrackItem] {
        guard let stored = mine.playlist(id: playlist.id) else { return [] }
        if let resolved = resolvedMine[stored.id], resolved.refs == stored.songs { return resolved.tracks }
        let provider = self.provider
        let tracks = await provider.tracks(for: stored.songs)
        guard provider === self.provider else { return tracks }
        remember(stored.id, refs: stored.songs, tracks: tracks)
        return tracks
    }

    private func remember(_ id: String, refs: [SongRef], tracks: [TrackItem]) {
        resolvedMine[id] = (refs, tracks)
        playlistMosaics[CadencePlaylist.idPrefix + id] = ArtworkSource.mosaic(of: tracks)
    }

    /// Why one of My Playlists can't have this name, if it can't.
    func problem(namingMine name: String, except playlist: PlaylistItem? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "A playlist needs a name." }
        if myPlaylists.contains(where: { $0.id != playlist?.id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            return "My Playlists already has one called “\(name)”."
        }
        return nil
    }

    /// Makes one of My Playlists (holding `seed`, if given); made from
    /// nothing, its page opens.
    func createMine(named raw: String, with seed: PlaylistSeed? = nil) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = problem(namingMine: name) {
            return show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
        }
        guard let seed else {
            let made = mine.create(named: name)
            show(Toast(text: "Created \(name)", symbol: "checkmark.circle.fill"))
            navigate(.playlist(made.item))
            return
        }
        let provider = self.provider
        if case .album = seed { show(Toast(text: "Creating \(name)…", symbol: "plus")) }
        Task {
            let songs: [TrackItem]
            switch seed {
            case .track(let track):
                songs = [track]
            case .album(let album, let loaded):
                do {
                    songs = if let loaded { loaded } else { try await provider.tracks(in: album) }
                } catch {
                    guard provider === self.provider else { return }
                    show(Toast(text: "Couldn't create \(name): \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill"))
                    return
                }
                guard provider === self.provider else { return }
                guard !songs.isEmpty else {
                    show(Toast(text: "“\(album.title)” has no songs to add", symbol: "exclamationmark.triangle.fill"))
                    return
                }
            }
            let refs = await provider.songRefs(for: songs, from: nil)
            guard provider === self.provider else { return }
            if let problem = problem(namingMine: name) {
                show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
                return
            }
            let found = refs.filter { $0.catalogID != nil || $0.libraryID != nil }
            mine.create(named: name, songs: found)
            if found.isEmpty {
                show(Toast(text: "Created \(name), but couldn't find “\(seed.title)” in Apple Music", symbol: "exclamationmark.triangle.fill"))
            } else if found.count < refs.count {
                show(Toast(text: "Created \(name) with \(found.count) of \(refs.count) songs from “\(seed.title)”",
                           symbol: "exclamationmark.triangle.fill"))
            } else {
                show(Toast(text: "Created \(name) with “\(seed.title)”", symbol: "checkmark.circle.fill"))
            }
        }
    }

    /// Copies a playlist into My Playlists, songs and all, and opens the copy.
    @discardableResult
    func copyToMine(_ playlist: PlaylistItem) -> Task<Void, Never> {
        let provider = self.provider, moves = navigationMoves
        show(Toast(text: "Copying \(playlist.name)…", symbol: "square.on.square"))
        return Task {
            let tracks: [TrackItem]
            do {
                tracks = try await self.tracks(in: playlist)
            } catch {
                guard provider === self.provider else { return }
                show(Toast(text: "Couldn't copy \(playlist.name): \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill"))
                return
            }
            let refs = await provider.songRefs(for: tracks, from: playlist)
            guard provider === self.provider else { return }
            let found = refs.filter { $0.catalogID != nil || $0.libraryID != nil }
            var name = playlist.name, n = 2
            while problem(namingMine: name) != nil { name = "\(playlist.name) \(n)"; n += 1 }
            let made = mine.create(named: name, songs: found, copiedFrom: playlist.name)
            let missing = refs.count - found.count
            show(missing == 0
                 ? Toast(text: "Copied \(playlist.name) to My Playlists", symbol: "checkmark.circle.fill")
                 : Toast(text: "Copied \(playlist.name); \(missing) of \(refs.count) songs aren't in Apple Music's catalog", symbol: "exclamationmark.triangle.fill"))
            if moves == navigationMoves { navigate(.playlist(made.item)) }
        }
    }

    // MARK: Folders

    /// The folder one of My Playlists is in, if any.
    func folder(of playlist: PlaylistItem) -> PlaylistFolder? {
        guard playlist.isCadence, let stored = mine.playlist(id: playlist.id) else { return nil }
        return mine.folder(of: stored)
    }

    /// My Playlists in a folder, or (nil) in none, newest change first.
    func myPlaylists(in folder: PlaylistFolder?) -> [PlaylistItem] {
        mine.all.filter { mine.folder(of: $0)?.id == folder?.id }.map(\.item)
    }

    /// Why a folder can't have this name, if it can't.
    func problem(namingFolder name: String, except folder: PlaylistFolder? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "A folder needs a name." }
        if myFolders.contains(where: { $0.id != folder?.id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            return "My Playlists already has a folder called “\(name)”."
        }
        return nil
    }

    /// Makes a folder in My Playlists, moving `playlist` into it if given.
    func createFolder(named raw: String, moving playlist: PlaylistItem? = nil) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = problem(namingFolder: name) {
            return show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
        }
        let folder = mine.createFolder(named: name)
        collapsedFolders.remove(folder.id)
        if let playlist, playlist.isCadence {
            mine.move(playlist.id, to: folder.id)
            mineChanged(playlist.id)
            show(Toast(text: "Moved \(playlist.name) to \(name)", symbol: "folder.fill"))
        } else {
            show(Toast(text: "Created folder \(name)", symbol: "folder.fill.badge.plus"))
        }
    }

    func renameFolder(_ folder: PlaylistFolder, to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != folder.name else { return }
        if let problem = problem(namingFolder: name, except: folder) {
            return show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
        }
        mine.renameFolder(folder.id, to: name)
        show(Toast(text: "Renamed folder to \(name)", symbol: "checkmark.circle.fill"))
    }

    /// Deletes a folder; its playlists stay in My Playlists.
    func deleteFolder(_ folder: PlaylistFolder) {
        let inside = mine.all.filter { $0.folderID == folder.id }.map(\.id)
        mine.deleteFolder(folder.id)
        for id in inside { mineChanged(id) }
        collapsedFolders.remove(folder.id)
        show(Toast(text: "Deleted folder \(folder.name)", symbol: "trash"))
    }

    /// Puts one of My Playlists in a folder, or (nil) takes it out of its folder.
    func move(_ playlist: PlaylistItem, to folder: PlaylistFolder?) {
        guard playlist.isCadence, let stored = mine.playlist(id: playlist.id) else { return }
        let from = mine.folder(of: stored)
        guard from?.id != folder?.id else { return }
        mine.move(stored.id, to: folder?.id)
        mineChanged(stored.id)
        if let folder {
            collapsedFolders.remove(folder.id)
            show(Toast(text: "Moved \(stored.name) to \(folder.name)", symbol: "folder.fill"))
        } else {
            show(Toast(text: "Moved \(stored.name) out of \(from?.name ?? "its folder")", symbol: "folder"))
        }
    }

    /// Deletes one of My Playlists, leaving its page if it's open.
    func deleteMine(_ playlist: PlaylistItem) {
        guard playlist.isCadence else { return }
        mine.delete(playlist.id)
        if stack.contains(where: { if case .playlist(let open) = $0 { open.id == playlist.id } else { false } }) {
            navigationMoves += 1
            leavePage()
            stack.removeAll { if case .playlist(let open) = $0 { open.id == playlist.id } else { false } }
        }
        show(Toast(text: "Deleted \(playlist.name)", symbol: "trash"))
    }

    /// Takes a song out of one of My Playlists (its first appearance).
    func remove(_ track: TrackItem, from playlist: PlaylistItem) {
        guard let stored = mine.playlist(id: playlist.id), let i = stored.songs.firstIndex(where: { $0.key == track.id }) else { return }
        var songs = stored.songs
        songs.remove(at: i)
        if let resolved = resolvedMine[stored.id], resolved.refs == stored.songs,
           let j = resolved.tracks.firstIndex(where: { $0.id == track.id }) {
            var tracks = resolved.tracks
            tracks.remove(at: j)
            remember(stored.id, refs: songs, tracks: tracks)
        }
        mine.setSongs(stored.id, songs)
        mineChanged(stored.id)
        show(Toast(text: "Removed “\(track.title)” from \(stored.name)", symbol: "minus.circle.fill"))
    }

    /// A playlist as it is now: My Playlists change under open pages (renamed
    /// here, or edited on another device).
    func fresh(_ playlist: PlaylistItem) -> PlaylistItem {
        playlist.isCadence ? mine.playlist(id: playlist.id)?.item ?? playlist : playlist
    }

    /// Changes when a playlist page should load its songs again.
    func revision(of playlist: PlaylistItem) -> String {
        let edits = playlistEdits[playlist.id] ?? 0
        guard playlist.isCadence, let stored = mine.playlist(id: playlist.id) else { return "\(edits)" }
        return "\(edits)|\(stored.modifiedAt.timeIntervalSince1970)"
    }

    /// Where My Playlists are kept, for their page.
    var mineLocation: String {
        guard provider.isLive else { return "On this device" }
        switch cloud.status {
        case .off: return "On this device only"
        case .noAccount: return "Sign in to iCloud to sync"
        case .failed: return "Couldn't sync with iCloud just now"
        case .starting, .syncing: return "Syncing with iCloud…"
        default: return "Synced with iCloud"
        }
    }

    /// Whether My Playlists' page offers Sync Now: synced through iCloud.
    var showsCloudSync: Bool {
        guard provider.isLive else { return false }
        switch cloud.status {
        case .off, .noAccount: return false
        default: return true
        }
    }

    /// What went wrong syncing, if it did, for the page's tooltip.
    var cloudProblem: String? {
        if case .failed(let message) = cloud.status { message } else { nil }
    }

    /// The open page and any routes to it catch up with a change.
    private func mineChanged(_ id: String) {
        guard let stored = mine.playlist(id: id) else { return }
        let item = stored.item
        playlistEdits[item.id, default: 0] += 1
        replace(item)
    }

    // MARK: Managing playlists

    /// Whether a playlist can be renamed and have its songs removed and
    /// reordered: one Cadence made, on iPhone and iPad.
    func canManage(_ playlist: PlaylistItem) -> Bool {
        playlist.isCadence || provider.canEditPlaylists && createdPlaylistIDs.contains(playlist.id)
    }

    /// Why a playlist can't have this name, if it can't: it's empty, or
    /// another playlist has it (songs are added by name on the Mac, so two
    /// playlists sharing one can't take songs).
    func problem(naming name: String, except playlist: PlaylistItem? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "A playlist needs a name." }
        if pendingPlaylistNames.contains(name.lowercased()) ||
            playlists.contains(where: { $0.id != playlist?.id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            return "You already have a playlist called “\(name)”."
        }
        return nil
    }

    /// What the name prompt's button does.
    func submit(_ prompt: PlaylistPrompt, name: String) {
        switch prompt {
        case .create(let seed): createPlaylist(named: name, with: seed)
        case .createMine(let seed): createMine(named: name, with: seed)
        case .duplicate(let playlist): duplicate(playlist, named: name)
        case .rename(let playlist): rename(playlist, to: name)
        case .delete(let playlist): deleteMine(playlist)
        case .createFolder(let playlist): createFolder(named: name, moving: playlist)
        case .renameFolder(let folder): renameFolder(folder, to: name)
        case .deleteFolder(let folder): deleteFolder(folder)
        }
    }

    func duplicateName(for playlist: PlaylistItem) -> String {
        let base = "\(fresh(playlist).name) Copy"
        var name = base, n = 2
        while (playlist.isCadence ? problem(namingMine: name) : problem(naming: name)) != nil {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }

    private func duplicate(_ playlist: PlaylistItem, named raw: String) {
        guard playlist.isCadence else { return createPlaylist(named: raw, duplicating: playlist) }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = problem(namingMine: name) {
            return show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
        }
        guard let source = mine.playlist(id: playlist.id) else {
            return show(Toast(text: "“\(playlist.name)” is no longer in My Playlists.", symbol: "exclamationmark.triangle.fill"))
        }
        // Copy stored references directly, including songs unavailable on this device.
        let made = mine.create(named: name, songs: source.songs, copiedFrom: source.copiedFrom, folderID: source.folderID)
        if let folderID = made.folderID { collapsedFolders.remove(folderID) }
        show(Toast(text: "Created \(name)", symbol: "checkmark.circle.fill"))
        navigate(.playlist(made.item))
    }

    /// Makes a library playlist. Unless started from a song or album, its page
    /// opens once the library lists it.
    func createPlaylist(named raw: String, with seed: PlaylistSeed? = nil, duplicating source: PlaylistItem? = nil) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = problem(naming: name) {
            return show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
        }
        let provider = self.provider, moves = navigationMoves
        pendingPlaylistNames.insert(name.lowercased())
        if let source {
            show(Toast(text: "Duplicating \(source.name)…", symbol: "plus.square.on.square"))
        } else if case .album = seed {
            show(Toast(text: "Creating \(name)…", symbol: "plus"))
        }
        Task {
            defer {
                if provider === self.provider { pendingPlaylistNames.remove(name.lowercased()) }
            }
            let made: PlaylistItem?
            do {
                let songs: [TrackItem]
                if let source {
                    songs = try await self.tracks(in: source)
                    guard provider === self.provider else { return }
                } else {
                    switch seed {
                    case .track(let track):
                        songs = [track]
                    case .album(let album, let loaded):
                        let albumTracks = if let loaded { loaded } else { try await provider.tracks(in: album) }
                        guard provider === self.provider else { return }
                        guard !albumTracks.isEmpty else { throw ProviderError.emptyAlbum }
                        songs = albumTracks
                    case nil:
                        songs = []
                    }
                }
                made = try await provider.createPlaylist(named: name, with: songs)
            } catch {
                Self.log.error("couldn't create a playlist: \(error.localizedDescription, privacy: .public)")
                guard provider === self.provider else { return }
                show(Toast(text: "Couldn't create \(name): \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill"))
                return
            }
            guard provider === self.provider else { return }
            if let made { createdPlaylistIDs.insert(made.id); noteChanged(made.id) }
            show(Toast(text: seed.map { "Created \(name) with “\($0.title)”" } ?? "Created \(name)", symbol: "checkmark.circle.fill"))
            // Apple Music's library can take a while to list it.
            for delay in provider.isLive ? [0, 2, 4, 8] : [0] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard provider === self.provider else { return }
                await refreshPlaylists()
                let found = made.flatMap { made in playlists.first { $0.id == made.id } }
                    ?? playlists.first { $0.name == name }
                guard let found else { continue }
                if made != nil { createdPlaylistIDs.insert(found.id) }
                if seed == nil, moves == navigationMoves { navigate(.playlist(found)) }
                return
            }
        }
    }

    func rename(_ playlist: PlaylistItem, to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != playlist.name else { return }
        if playlist.isCadence {
            if let problem = problem(namingMine: name, except: playlist) {
                return show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
            }
            mine.rename(playlist.id, to: name)
            mineChanged(playlist.id)
            return show(Toast(text: "Renamed to \(name)", symbol: "checkmark.circle.fill"))
        }
        if let problem = problem(naming: name, except: playlist) {
            return show(Toast(text: problem, symbol: "exclamationmark.triangle.fill"))
        }
        let provider = self.provider
        Task {
            let renamed: PlaylistItem
            do {
                renamed = try await provider.rename(playlist, to: name)
            } catch {
                guard provider === self.provider else { return }
                show(Toast(text: "Couldn't rename \(playlist.name): \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill"))
                return
            }
            guard provider === self.provider else { return }
            replace(renamed)
            show(Toast(text: "Renamed to \(renamed.name)", symbol: "checkmark.circle.fill"))
        }
    }

    /// Saves a playlist's songs after removing and reordering them.
    func saveTracks(_ tracks: [TrackItem], of playlist: PlaylistItem) {
        editingPlaylistID = nil
        if playlist.isCadence {
            guard let stored = mine.playlist(id: playlist.id) else { return }
            // Songs that couldn't be looked up aren't on the page; they stay, at the end.
            let byKey = Dictionary(stored.songs.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            let shown = Set(resolvedMine[stored.id]?.tracks.map(\.id) ?? [])
            let songs = tracks.compactMap { byKey[$0.id] } + stored.songs.filter { !shown.contains($0.key) }
            remember(stored.id, refs: songs, tracks: tracks)
            mine.setSongs(stored.id, songs)
            mineChanged(stored.id)
            show(Toast(text: "Saved \(stored.name)", symbol: "checkmark.circle.fill"))
            return
        }
        // The page shows the new order straight away.
        savedTracks[playlist.id] = tracks
        let provider = self.provider
        Task {
            do {
                try await provider.replaceTracks(of: playlist, with: tracks)
            } catch {
                guard provider === self.provider else { return }
                savedTracks[playlist.id] = nil
                playlistEdits[playlist.id, default: 0] += 1
                show(Toast(text: "Couldn't save \(playlist.name): \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill"))
                return
            }
            guard provider === self.provider else { return }
            if playlist.trackCount == nil {
                playlistSizes[playlist.id] = tracks.count
                UserDefaults.standard.set(playlistSizes, forKey: Self.sizesKey)
            }
            show(Toast(text: "Saved \(playlist.name)", symbol: "checkmark.circle.fill"))
            await playlistChanged(playlist)
        }
    }

    /// Puts a changed playlist in place of the old one, in the library and in
    /// the pages it's open on (the same playlist, so they stay put).
    private func replace(_ playlist: PlaylistItem) {
        if let i = playlists.firstIndex(of: playlist) { playlists[i] = playlist }
        stack = stack.map { route in
            if case .playlist(let old) = route, old.id == playlist.id { .playlist(playlist) } else { route }
        }
    }

    func show(_ toast: Toast) {
        self.toast = toast
        toastClear?.cancel()
        toastClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// The Playlists page's order.
    func sortedPlaylists(by sort: PlaylistSort, filter: String = "") -> [PlaylistItem] {
        let filtered = filter.isEmpty ? playlists : playlists.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        let byName = filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        switch sort {
        case .recent:
            // Played in Cadence (newest first), then what Apple Music lists as
            // recently played, then the library's own order.
            func rank(_ p: PlaylistItem) -> (Date, Int) {
                (playlistPlayedAt[p.id] ?? .distantPast, recentPlaylistNames.firstIndex(of: p.name) ?? recentPlaylistNames.count)
            }
            return filtered.enumerated().sorted { a, b in
                let (ra, rb) = (rank(a.element), rank(b.element))
                if ra.0 != rb.0 { return ra.0 > rb.0 }
                if ra.1 != rb.1 { return ra.1 < rb.1 }
                return a.offset < b.offset
            }.map(\.element)
        case .name:
            return byName
        case .size:
            // Biggest first; any still being counted go last.
            return byName.enumerated().sorted { a, b in
                let (sa, sb) = (size(of: a.element) ?? -1, size(of: b.element) ?? -1)
                return sa != sb ? sa > sb : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// A library playlist's cover: a grid of its songs' covers once they've
    /// loaded, its own artwork until then.
    func artwork(for playlist: PlaylistItem) -> ArtworkSource {
        playlistMosaics[playlist.id] ?? playlist.artwork
    }

    func size(of playlist: PlaylistItem) -> Int? {
        playlist.trackCount ?? playlistSizes[playlist.id]
    }

    /// Loads each playlist's songs, a few at a time, for what the playlist
    /// doesn't say itself: its song count (for Largest and the cards) and its
    /// cover grid. Everything the first time a launch and on `recount`
    /// (Reload library); otherwise only what's missing, which retries failures.
    private func countPlaylistSizes(recount: Bool = false) {
        let everything = recount || !countedSizes
        let pending = playlists.filter {
            everything || playlistMosaics[$0.id] == nil || ($0.trackCount == nil && playlistSizes[$0.id] == nil)
        }
        guard !pending.isEmpty else { return }
        // One count at a time; a recount replaces one under way.
        if countTask != nil, !recount { return }
        countTask?.cancel()
        let provider = self.provider
        uncountedPlaylists.subtract(pending.map(\.id))
        countTask = Task {
            var queue = pending[...]
            await withTaskGroup(of: (PlaylistItem, [TrackItem]?).self) { group in
                func next() {
                    guard let playlist = queue.popFirst() else { return }
                    group.addTask { @MainActor in (playlist, try? await provider.tracks(in: playlist)) }
                }
                for _ in 0..<4 { next() }
                for await (playlist, tracks) in group {
                    let id = playlist.id
                    guard !Task.isCancelled, provider === self.provider else { continue }
                    if let tracks {
                        if let mosaic = ArtworkSource.mosaic(of: tracks) { playlistMosaics[id] = mosaic }
                        if playlist.trackCount == nil { playlistSizes[id] = tracks.count }
                    } else if playlist.trackCount == nil {
                        // An old count may no longer be right; without one it
                        // sorts last and is tried again next time.
                        playlistSizes[id] = nil
                        uncountedPlaylists.insert(id)
                    }
                    next()
                }
            }
            guard !Task.isCancelled, provider === self.provider else { return }
            countedSizes = true
            countTask = nil
            UserDefaults.standard.set(playlistSizes, forKey: Self.sizesKey)
        }
    }

    /// Stops counting for a library that's being replaced.
    private func resetPlaylistCounts() {
        countTask?.cancel()
        countTask = nil
        countedSizes = false
        uncountedPlaylists = []
        playlistMosaics = [:]
        editablePlaylistIDs = []
        playlistEdits = [:]
        savedTracks = [:]
        pendingPlaylistNames = []
        resolvedMine = [:]
        editingPlaylistID = nil
        playlistPrompt = nil
    }

    // MARK: Layout

    /// What belongs to the page being left.
    private func leavePage() {
        editingPlaylistID = nil
        showAllPopular = false
        popularSongCount = 0
    }

    func resetPanelWidths() {
        sidebarWidth = 232
        nowPanelWidth = 340
    }

    func toggleSidebar() {
        sidebarHidden.toggle()
    }

    func toggleNowPlayingMode() {
        nowPlayingMode = !nowPlayingMode && player.current != nil
    }

    // MARK: Navigation

    func select(_ section: SidebarSection) {
        navigationMoves += 1
        leavePage()
        self.section = section
        stack = []
        nowPlayingMode = false
    }

    func navigate(_ route: Route) {
        navigationMoves += 1
        if route != self.route { leavePage() }
        nowPlayingMode = false
        guard route != self.route else { return }
        stack.append(route)
    }

    func back() {
        navigationMoves += 1
        leavePage()
        _ = stack.popLast()
    }

    func open(_ item: ShelfItem) {
        switch item {
        case .album(let album): navigate(.album(album))
        case .playlist(let playlist): navigate(.playlist(playlist))
        }
    }

    func openArtist(id: String?, name: String) {
        navigate(.artist(ArtistItem(id: id ?? "name:\(name)", name: name, genre: nil, artwork: .none)))
    }

    /// Opens a song's Other Versions page: its clean or explicit version and
    /// other takes of it.
    func openVersions(of track: TrackItem) {
        navigate(.versions(track))
    }

    // MARK: Playback helpers

    // MARK: Tempo

    /// The playing song a beat per minute faster (`steps` > 0) or slower,
    /// from now on.
    func nudgeTempo(by steps: Int) {
        guard let track = player.current else { return }
        tempo.nudge(track, by: steps)
    }

    /// The playing song back at its recorded speed.
    func resetTempo() {
        guard let track = player.current else { return }
        tempo.reset(track)
    }

    func play(_ tracks: [TrackItem], startAt index: Int = 0, shuffled: Bool? = nil, from source: QueueSource? = nil) {
        player.play(tracks, startAt: index, shuffled: shuffled, from: source)
        if let source, source.kind == .playlist, let id = source.id {
            playlistPlayedAt[id] = Date()
            UserDefaults.standard.set(playlistPlayedAt, forKey: Self.playedKey)
        }
    }

    /// Loads an album or playlist and plays it, unless something else was
    /// played (or another one asked for) while it loaded.
    func play(_ item: ShelfItem, shuffled: Bool? = false) async {
        // Claimed now, while loading: a restore finishing meanwhile gives way.
        let claim = player.claim(), provider = self.provider
        let tracks: [TrackItem]?, source: QueueSource
        switch item {
        case .album(let album):
            tracks = try? await provider.tracks(in: album)
            source = .album(album)
        case .playlist(let playlist):
            tracks = try? await self.tracks(in: playlist)
            source = .playlist(playlist)
        }
        guard let tracks, player.stillCurrent(claim), provider === self.provider else { return }
        play(tracks, shuffled: shuffled, from: source)
    }

    /// Opens the album a song is on.
    func openAlbum(of track: TrackItem) {
        let moves = navigationMoves, provider = self.provider
        Task {
            // Not if you've gone somewhere else while it was being looked up.
            guard let album = await provider.album(for: track), moves == navigationMoves, provider === self.provider else { return }
            navigate(.album(album))
        }
    }

    /// Opens the page for where the music is playing from.
    func open(_ source: QueueSource) {
        switch source.kind {
        case .playlist:
            if let route = source.route {
                navigate(route)
            } else if let playlist = (playlists + myPlaylists).first(where: { $0.id == source.id }) {
                navigate(.playlist(playlist))
            }
        case .artist:
            if let route = source.route { navigate(route) } else { openArtist(id: source.id, name: source.title) }
        case .album:
            if let route = source.route { navigate(route) }
        case .trending:
            select(.discover)
        case .search:
            palette.present()
            palette.query = source.title.trimmingCharacters(in: CharacterSet(charactersIn: "“”"))
        }
    }

    #if os(macOS)
    // MARK: Keyboard

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors are always called on the main thread.
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return handled ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        if palette.isPresented {
            switch event.keyCode {
            case 125: palette.move(1); return true
            case 126: palette.move(-1); return true
            case 36, 76:
                // ⌘↩ and ⌥↩ queue a selected song; on anything else they're
                // left to the menus (⌘↩ is Play/Pause).
                let entry = palette.entries.indices.contains(palette.selection) ? palette.entries[palette.selection] : nil
                switch modifiers {
                case []: palette.runSelection()
                case .command where entry?.playNext != nil: palette.runSelection(.playNext)
                case .option where entry?.addToQueue != nil: palette.runSelection(.addToQueue)
                case .shift where entry?.track != nil || entry?.album != nil: palette.runSelection(.addToPlaylist)
                case .option: palette.runSelection()
                default: return false
                }
                return true
            case 53: palette.back(); return true
            default: return false
            }
        }
        if nowPlayingMode, event.keyCode == 53 {
            nowPlayingMode = false
            return true
        }
        let editingText = NSApp.keyWindow?.firstResponder is NSTextView
        if event.keyCode == 49, modifiers.isEmpty, !editingText, phase == .ready {
            player.toggle()
            return true
        }
        return false
    }
    #endif
}
