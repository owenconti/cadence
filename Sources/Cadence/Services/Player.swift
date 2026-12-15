import Foundation
import Observation
import os

/// Owns the play queue and decides what plays; a `LiveEngine` does the
/// playing (Apple Music, or the simulated engine for the demo library).
@MainActor
@Observable
final class Player {
    enum Backend { case demo, musicKit }

    var backend: Backend = .demo {
        didSet {
            engine = backend == .musicKit ? MusicKitEngine() : SimulatedEngine()
            engine.crossfade = crossfade
            engine.repeatMode = repeatMode
        }
    }

    /// Off: playback stops after the last song. All: the queue starts over
    /// from its first song (shuffled, in the same shuffled order). One: the
    /// current song plays again; Next still moves on.
    enum RepeatMode: String, CaseIterable {
        case off, all, one

        /// What the repeat button (and ⌘R) goes to next.
        var next: RepeatMode {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }

        var title: String {
            switch self {
            case .off: "Repeat Off"
            case .all: "Repeat All"
            case .one: "Repeat One"
            }
        }

        var symbol: String { self == .one ? "repeat.1" : "repeat" }

        /// As a command that switches to this mode (menus, ⌘K).
        var menuTitle: String {
            switch self {
            case .off: "Turn Repeat Off"
            case .all: "Repeat All"
            case .one: "Repeat One"
            }
        }
    }

    /// Kept on this device, across restarts and launches.
    private(set) var repeatMode: RepeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: Player.repeatKey) ?? "") ?? .off
    private static let repeatKey = "cadence.repeat"

    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.repeatKey)
        engine.repeatMode = mode
        repeatSentAt = Date()
    }

    /// When the repeat mode was last given to the engine; it may take a
    /// moment to report it back.
    @ObservationIgnored private var repeatSentAt = Date.distantPast

    func cycleRepeat() { setRepeat(repeatMode.next) }

    /// Whether songs can fade into each other here: Apple's player only
    /// offers it on iPhone and iPad.
    static var canCrossfade: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// Seconds each song fades into the next (0: off). Kept on this device.
    var crossfade: TimeInterval = Player.canCrossfade ? UserDefaults.standard.double(forKey: Player.crossfadeKey) : 0 {
        didSet {
            UserDefaults.standard.set(crossfade, forKey: Self.crossfadeKey)
            engine.crossfade = crossfade
        }
    }
    static let crossfadeChoices: [TimeInterval] = [3, 5, 8, 10, 12]
    private static let crossfadeKey = "cadence.crossfade"
    /// What plays the music. Every command reaches it through `live`, in order.
    @ObservationIgnored private(set) var engine: LiveEngine = SimulatedEngine()

    private(set) var queue: [TrackItem] = []
    /// One key per queued copy of a song, in step with `queue`, so the same
    /// song queued twice stays two distinct entries (shuffle, saving).
    @ObservationIgnored private(set) var keys: [Int] = []
    @ObservationIgnored private var lastKey = 0
    private(set) var index: Int?
    /// Shown as playing: what was asked for, or what the engine reports once
    /// no command is still on its way.
    private(set) var isPlaying = false
    private(set) var position: TimeInterval = 0
    /// Where the queue came from (a playlist, album, …).
    private(set) var source: QueueSource?
    /// Shuffle mode: songs after the current one play in random order, after
    /// any you queued.
    private(set) var isShuffled = false
    /// Songs queued with Play Next or Add to Queue, by key. While shuffled
    /// they play before the rest of the list, in the order they were queued,
    /// and stay queued when another song is picked or shuffle is toggled.
    private(set) var queuedKeys: Set<Int> = []
    /// The queue's own order, to return to when shuffle is turned off.
    @ObservationIgnored private(set) var unshuffled: [TrackItem]?
    @ObservationIgnored private var unshuffledKeys: [Int]?
    /// A short message about something that didn't work (a song Apple Music
    /// wouldn't queue), shown in the Now panel for a few seconds.
    private(set) var notice: String?
    @ObservationIgnored private var noticeClear: Task<Void, Never>?

    /// What was last asked for. Commands act on this when their turn comes,
    /// so a later pause wins over an earlier play still in flight.
    @ObservationIgnored private var wantsPlaying = false
    /// Engine commands not yet finished; until they are, its reported play
    /// state is out of date and doesn't overwrite `isPlaying`.
    @ObservationIgnored private var pendingCommands = 0
    /// Queue replacements not yet handed to the engine; until they are, its
    /// time and current entry belong to the old queue.
    @ObservationIgnored private var pendingStarts = 0
    @ObservationIgnored private var commandChain: Task<Void, Never>?
    /// When the last command finished; the engine takes a moment to report
    /// its effect.
    @ObservationIgnored private var settledAt = Date.distantPast
    /// Bumped whenever the engine is to get a new queue, so a command meant
    /// for an older one gives up instead of acting on the new one.
    @ObservationIgnored private var liveGeneration = 0
    /// Bumped by every user request to play something (including one still
    /// loading its songs, via `claim`), so work begun before, like restoring
    /// the saved queue, can tell it's been overtaken.
    @ObservationIgnored private(set) var revision = 0

    /// The speed each song plays at (1 is as recorded); see `TempoStore`.
    @ObservationIgnored var rateFor: (@MainActor (TrackItem) -> Double)?
    /// Told when a different song (or copy of one) becomes current, with the
    /// one after it, so their tempos can be looked up ahead of time.
    @ObservationIgnored var onSongChange: (@MainActor (TrackItem, TrackItem?) -> Void)?
    @ObservationIgnored private var announcedKey: Int?
    /// The speed last given to the engine, for which entry, and when.
    @ObservationIgnored private var appliedRate: (key: Int, rate: Double, at: Date)?

    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var lastUnmatchedEntry: String?
    private static let log = Logger(subsystem: "com.owenconti.cadence", category: "player")

    var current: TrackItem? {
        guard let index, queue.indices.contains(index) else { return nil }
        return queue[index]
    }

    var upNext: ArraySlice<TrackItem> {
        guard let index, index + 1 < queue.count else { return [] }
        return queue[(index + 1)...]
    }

    /// Under Repeat All, the songs that play again once the queue runs out,
    /// as places in `queue`: from the first up to the one before the current.
    var repeatsNext: [Int] {
        guard repeatMode == .all, let index else { return [] }
        return Array(queue.indices.prefix(index))
    }

    /// The song that plays after this one runs out (for looking up its tempo
    /// ahead of time).
    var following: TrackItem? {
        switch repeatMode {
        case .one: current
        case .all: upNext.first ?? queue.first
        case .off: upNext.first
        }
    }

    /// Whether Next has somewhere to go: under either repeat mode, Next on
    /// the last song starts the queue over.
    var canSkipForward: Bool { !upNext.isEmpty || (repeatMode != .off && current != nil) }

    /// The songs you queued that are still to come, as places in `queue`.
    var queuedUpNext: [Int] {
        guard let index else { return [] }
        return queue.indices.dropFirst(index + 1).filter { queuedKeys.contains(keys[$0]) }
    }

    /// Up Next as listed, as places in `queue`: every song still to come
    /// (shuffled, the songs you queued are first).
    var shownUpNext: [Int] {
        guard let index else { return [] }
        return Array(queue.indices.dropFirst(index + 1))
    }

    /// For saving: the songs you queued, as places in `queue`.
    var queuedPositions: [Int] { keys.indices.filter { queuedKeys.contains(keys[$0]) } }

    /// For saving: each entry of the queue's own order, as a place in `queue`.
    var unshuffledPositions: [Int]? {
        guard let unshuffledKeys else { return nil }
        let place = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
        let positions = unshuffledKeys.compactMap { place[$0] }
        return positions.count == unshuffledKeys.count ? positions : nil
    }

    /// Which copy of the current song is playing, counted in the order the
    /// list was played from (`unshuffled`, else the queue): 0 for the first.
    /// Lets a song list mark the right row when a song appears twice.
    var currentCopy: Int? {
        guard let index, let current else { return nil }
        let key = keys[index]
        let order: [(Int, String)] = if let unshuffledKeys, let unshuffled {
            zip(unshuffledKeys, unshuffled.map(\.id)).map { ($0, $1) }
        } else {
            zip(keys, queue.map(\.id)).map { ($0, $1) }
        }
        var copy = 0
        for (k, id) in order where id == current.id {
            if k == key { return copy }
            copy += 1
        }
        return nil
    }

    init() {
        engine.crossfade = crossfade
        engine.repeatMode = repeatMode
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }
    }

    private func newKey() -> Int {
        lastKey += 1
        return lastKey
    }

    private func setPlaying(intent playing: Bool) {
        wantsPlaying = playing
        isPlaying = playing
    }

    // MARK: Commands

    /// Marks a request to play something that still has to load its songs:
    /// anything begun before (a restore) gives way. Check `stillCurrent`
    /// with the result once loaded.
    func claim() -> Int {
        revision += 1
        return revision
    }

    func stillCurrent(_ claim: Int) -> Bool { revision == claim }

    /// Plays `tracks` from `start`. `shuffled` turns shuffle mode on or off;
    /// nil keeps the current mode (picking a song while shuffled plays it
    /// first, then the songs you queued, then the rest shuffled).
    func play(_ tracks: [TrackItem], startAt start: Int = 0, shuffled: Bool? = nil, from source: QueueSource? = nil) {
        guard !tracks.isEmpty else { return }
        revision += 1
        self.source = source
        let startIndex = min(max(start, 0), tracks.count - 1)
        let tracksKeys = tracks.map { _ in newKey() }
        var order = Array(tracks.indices)
        // Songs you queued stay queued while shuffle stays on.
        let carried = (shuffled ?? isShuffled) && isShuffled ? queuedUpNext.map { queue[$0] } : []
        isShuffled = shuffled ?? isShuffled
        if isShuffled {
            unshuffled = tracks
            unshuffledKeys = tracksKeys
            if shuffled == true {
                order.shuffle()
            } else {
                order.remove(at: startIndex)
                order = [startIndex] + order.shuffled()
            }
        } else {
            unshuffled = nil
            unshuffledKeys = nil
        }
        keys = order.map { tracksKeys[$0] }
        queue = order.map { tracks[$0] }
        let carriedKeys = carried.map { _ in newKey() }
        if !carried.isEmpty {
            // Right after the first song (shuffled, it's always at 0).
            keys.insert(contentsOf: carriedKeys, at: 1)
            queue.insert(contentsOf: carried, at: 1)
        }
        queuedKeys = Set(carriedKeys)
        index = isShuffled ? 0 : startIndex
        position = 0
        setPlaying(intent: true)
        startLive(at: index ?? 0)
    }

    /// Picks up a queue carried over from before a restart. Not a request of
    /// its own: a play asked for meanwhile has already won (see `claim`).
    /// `unshuffledPositions` is the queue's own order as places in `tracks`;
    /// older saves only have the songs (`unshuffled`).
    func resume(_ tracks: [TrackItem], at start: Int, position: TimeInterval, playing: Bool, shuffled: Bool = false,
                unshuffledPositions: [Int]? = nil, unshuffled: [TrackItem]? = nil, queuedPositions: [Int]? = nil,
                from source: QueueSource? = nil) {
        guard tracks.indices.contains(start) else { return }
        self.source = source
        isShuffled = shuffled
        keys = tracks.map { _ in newKey() }
        queue = tracks
        queuedKeys = Set((queuedPositions ?? []).filter(tracks.indices.contains).map { keys[$0] })
        if shuffled, let positions = unshuffledPositions, positions.allSatisfy(tracks.indices.contains) {
            self.unshuffled = positions.map { tracks[$0] }
            unshuffledKeys = positions.map { keys[$0] }
        } else if shuffled, let unshuffled {
            // Copies of a song pair up in order of appearance.
            var pool: [String: [Int]] = [:]
            for (track, key) in zip(tracks, keys) { pool[track.id, default: []].append(key) }
            unshuffledKeys = unshuffled.map { track in pool[track.id]?.isEmpty == false ? pool[track.id]!.removeFirst() : newKey() }
            self.unshuffled = unshuffled
        } else {
            self.unshuffled = nil
            unshuffledKeys = nil
        }
        index = start
        self.position = min(max(position, 0), tracks[start].duration)
        setPlaying(intent: playing)
        startLive(at: start, from: self.position)
    }

    func toggle() {
        guard current != nil else { return }
        setPlaying(intent: !wantsPlaying)
        // Acts on the latest intent when its turn comes.
        live { engine in
            if self.wantsPlaying {
                try await engine.play()
                self.appliedRate = nil
                self.applyRate()
            } else {
                engine.pause()
            }
        }
    }

    /// The next song. Under Repeat One too (repeat stays on). On the last
    /// song with either repeat mode, starts the queue over from its first.
    func next() {
        guard let index else { return }
        if index + 1 >= queue.count, repeatMode != .off {
            // Handed over as a fresh start rather than a skip, so it works the
            // same whatever the engine does at the end of its queue.
            revision += 1
            wrapped()
            self.index = 0
            position = 0
            startLive(at: 0)
            return
        }
        live { engine in try await engine.skipToNext() }
        if index + 1 < queue.count {
            self.index = index + 1
            position = 0
        } else {
            setPlaying(intent: false)
            position = 0
        }
    }

    /// The queue has started over (Repeat All): the songs you queued have
    /// played, and from here on they're part of the list like the rest.
    private func wrapped() {
        Self.log.info("repeating the queue from its first song")
        queuedKeys = []
    }

    /// A few seconds into a song, restarts it; otherwise goes back a song.
    func previous() { previous(always: false) }

    /// `always` goes back a song regardless (swiping the phone's Now Playing).
    func previous(always: Bool) {
        guard let index else { return }
        if index == 0 || (position > 3 && !always) {
            seek(to: 0)
            return
        }
        live { engine in try await engine.skipToPrevious() }
        self.index = index - 1
        position = 0
    }

    /// Plays the song at `target` in the queue. By position rather than by
    /// song, since the same song can be queued more than once.
    func jump(toQueueIndex target: Int) {
        guard queue.indices.contains(target) else { return }
        revision += 1
        index = target
        position = 0
        setPlaying(intent: true)
        startLive(at: target)
    }

    func seek(to time: TimeInterval) {
        position = max(0, time)
        let time = position
        live { engine in engine.playbackTime = time }
    }

    func playNext(_ track: TrackItem) {
        guard index != nil else { play([track]); return }
        // Mirrors the engine's queue exactly (no de-duplicating), so positions
        // in the two stay aligned for syncing the current song. Ours changes
        // only once the engine has taken the song.
        insertLive(track, afterCurrent: true) { [weak self] _ in
            guard let self, let index = self.index else { return }
            let key = self.newKey()
            self.queuedKeys.insert(key)
            if let keys = self.unshuffledKeys, let at = keys.firstIndex(of: self.keys[index]) {
                self.unshuffledKeys?.insert(key, at: at + 1)
                self.unshuffled?.insert(track, at: at + 1)
            }
            self.keys.insert(key, at: index + 1)
            self.queue.insert(track, at: index + 1)
        }
    }

    /// At the end of the queue; while shuffled, after the songs you queued
    /// before it but ahead of the rest of the list.
    func addToQueue(_ track: TrackItem) {
        guard index != nil else { play([track]); return }
        let shuffled = isShuffled
        insertLive(track, afterCurrent: shuffled, behindQueued: shuffled) { [weak self] at in
            guard let self else { return }
            let key = self.newKey()
            self.queuedKeys.insert(key)
            if let at {
                self.keys.insert(key, at: at)
                self.queue.insert(track, at: at)
            } else {
                self.keys.append(key)
                self.queue.append(track)
            }
            self.unshuffledKeys?.append(key)
            self.unshuffled?.append(track)
        }
    }

    /// Runs `apply` once the engine has queued `track`; if it won't, nothing
    /// changes and the Now panel says so. If the queue is replaced before or
    /// while it's being added, it's dropped from ours too: the engine gets
    /// the new queue next, without it.
    ///
    /// `behindQueued` (with `afterCurrent`) then moves it behind the songs
    /// you queued that come right after the current one, in the engine too,
    /// and gives `apply` the place in `queue` it belongs at.
    private func insertLive(_ track: TrackItem, afterCurrent: Bool, behindQueued: Bool = false,
                            apply: @escaping @MainActor (Int?) -> Void) {
        let generation = liveGeneration
        enqueue { engine in
            guard generation == self.liveGeneration else { return }
            do {
                // The engine may have moved on a song since the last tick.
                if self.pendingStarts == 0 { self.syncCurrentEntry() }
                try await engine.insert(track, afterCurrent: afterCurrent)
                guard generation == self.liveGeneration else { return }
                guard behindQueued, let index = self.index else { return apply(nil) }
                let upcoming = self.queue.count - index - 1
                let skip = (index + 1 ..< self.queue.count).prefix { self.queuedKeys.contains(self.keys[$0]) }.count
                apply(index + 1 + skip)
                if skip > 0 {
                    // The engine has it first; it goes `skip` places later.
                    let order = Array(1 ... skip) + [0] + Array((skip + 1) ..< (upcoming + 1))
                    if !engine.reorderUpcoming(order) {
                        Self.log.error("the player's songs up next don't line up with ours; rebuilding its queue")
                        self.startLive(at: index, from: self.position)
                    }
                }
            } catch {
                Self.log.error("couldn't queue \(track.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self.report("Couldn't queue “\(track.title)”: \(error.localizedDescription)")
            }
        }
    }

    func report(_ message: String) {
        notice = message
        noticeClear?.cancel()
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func toggleShuffle() { setShuffle(!isShuffled) }

    /// Turning shuffle on shuffles the songs after this one; turning it off
    /// puts them back in the queue's own order. Either way the songs you
    /// queued come first, as queued. The playing song is never touched, so
    /// playback carries on uninterrupted.
    func setShuffle(_ on: Bool) {
        guard on != isShuffled else { return }
        isShuffled = on
        guard let index else { return }
        let all = Array(queue.indices.dropFirst(index + 1))
        let queuedFirst = all.filter { queuedKeys.contains(keys[$0]) }
        let upcoming = all.filter { !queuedKeys.contains(keys[$0]) }
        if on {
            unshuffled = queue
            unshuffledKeys = keys
            reorderUpcoming(queuedFirst + upcoming.shuffled())
        } else {
            // The entries still to come, in the queue's own order; by key, so
            // a song queued twice puts back the copy that's actually left.
            let place = Dictionary(uniqueKeysWithValues: upcoming.map { (keys[$0], $0) })
            var ordered = (unshuffledKeys ?? []).compactMap { place[$0] }
            let placed = Set(ordered)
            ordered += upcoming.filter { !placed.contains($0) }
            unshuffled = nil
            unshuffledKeys = nil
            reorderUpcoming(queuedFirst + ordered)
        }
    }

    // MARK: Editing Up Next

    /// Moves songs within Up Next as listed (`shownUpNext`), as a list's drag
    /// does. Songs not listed keep their places.
    func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let index else { return }
        let rows = shownUpNext
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        guard moved != rows else { return }
        let listed = Set(rows)
        var next = moved.makeIterator()
        let order = queue.indices.dropFirst(index + 1).map { listed.contains($0) ? next.next()! : $0 }
        reorderUpcoming(order)
    }

    /// Takes songs out of Up Next as listed (`shownUpNext`), by their place there.
    func removeUpNext(atOffsets offsets: IndexSet) {
        guard let index else { return }
        let rows = shownUpNext
        let doomed = offsets.compactMap { rows.indices.contains($0) ? rows[$0] : nil }.sorted(by: >)
        guard !doomed.isEmpty else { return }
        let upcoming = queue.count - index - 1
        let engineOffsets = doomed.map { $0 - (index + 1) }
        for i in doomed {
            let key = keys[i]
            keys.remove(at: i)
            queue.remove(at: i)
            queuedKeys.remove(key)
            if let at = unshuffledKeys?.firstIndex(of: key) {
                unshuffledKeys?.remove(at: at)
                unshuffled?.remove(at: at)
            }
        }
        let generation = liveGeneration
        live { engine in
            guard generation == self.liveGeneration else { return }
            if !engine.removeUpcoming(engineOffsets, of: upcoming) {
                Self.log.error("the player's songs up next don't line up with ours; rebuilding its queue")
                // It may have moved on a song meanwhile: follow it first.
                self.syncCurrentEntry()
                guard let index = self.index else { return }
                self.startLive(at: index, from: engine.playbackTime)
            }
        }
    }

    /// Puts the entries after the current one in `order` (queue indices), and
    /// moves the engine's entries to match without restarting what's playing.
    private func reorderUpcoming(_ order: [Int]) {
        guard let index else { return }
        let offsets = order.map { $0 - (index + 1) }
        keys.replaceSubrange((index + 1)..., with: order.map { keys[$0] })
        queue.replaceSubrange((index + 1)..., with: order.map { queue[$0] })
        let generation = liveGeneration
        live { engine in
            guard generation == self.liveGeneration else { return }
            if !engine.reorderUpcoming(offsets) {
                Self.log.error("the player's songs up next don't line up with ours; rebuilding its queue")
                self.startLive(at: index, from: self.position)
            }
        }
    }

    /// Swaps in working artwork for queued songs, by song ID. Nothing else
    /// about the queue or playback changes.
    func refreshArtwork(_ artwork: [String: ArtworkSource]) {
        guard !artwork.isEmpty else { return }
        func updated(_ track: TrackItem) -> TrackItem {
            guard let fresh = artwork[track.id] else { return track }
            var track = track
            track.artwork = fresh
            return track
        }
        queue = queue.map(updated)
        unshuffled = unshuffled?.map(updated)
    }

    func stop() {
        revision += 1
        liveGeneration += 1
        live { engine in engine.stop() }
        keys = []
        queue = []
        queuedKeys = []
        unshuffled = nil
        unshuffledKeys = nil
        source = nil
        index = nil
        setPlaying(intent: false)
        position = 0
    }

    /// For system controls (media keys, Control Center).
    func setPlaying(_ playing: Bool) {
        if playing != wantsPlaying { toggle() }
    }

    // MARK: Clock

    private func tick() {
        guard current != nil else { return }
        // Time and the current song carry on during other commands (adding a
        // song, say); only a queue not yet handed over makes them stale.
        if pendingStarts == 0 {
            position = engine.playbackTime
            syncCurrentEntry()
            applyRate()
        }
        followRepeatMode()
        announceSong()
        // The play state, though, is only believed once commands have landed.
        guard pendingCommands == 0, Date().timeIntervalSince(settledAt) > 1 else { return }
        let playing = engine.isPlaying
        if playing != isPlaying {
            // Paused, played or run out from outside (headphones, another app,
            // the end of the queue).
            isPlaying = playing
            wantsPlaying = playing
        }
    }

    /// Follows the engine onto whichever song it's playing. Its entries
    /// mirror our queue, so match by position; if they don't line up (songs
    /// it couldn't play), fall back to the nearest same title and artist.
    private func syncCurrentEntry() {
        guard let entry = engine.currentEntry else { return }
        var match: Int?
        if entry.count == queue.count, queue.indices.contains(entry.position), queue[entry.position].title == entry.title {
            match = entry.position
        } else {
            let here = index ?? 0
            match = queue.indices
                .filter { queue[$0].title == entry.title && (entry.artist == nil || queue[$0].artistName == entry.artist) }
                .min { abs($0 - here) < abs($1 - here) }
        }
        if let match {
            if match != index {
                // The engine ran off the end and went back to the start.
                if match == 0, index == queue.count - 1, queue.count > 1, repeatMode == .all { wrapped() }
                Self.log.info("now playing #\(match, privacy: .public) \(entry.title, privacy: .public) (was #\(self.index ?? -1, privacy: .public))")
                index = match
            }
        } else if lastUnmatchedEntry != entry.title {
            lastUnmatchedEntry = entry.title
            Self.log.error("can't find \(entry.title, privacy: .public) – \(entry.artist ?? "", privacy: .public) in our queue of \(self.queue.count, privacy: .public); the player has \(entry.count, privacy: .public) entries")
        }
    }

    /// Keeps the engine's repeat mode and ours the same. On iPhone and iPad,
    /// Apple Music's own controls (Control Center, CarPlay, the Lock Screen)
    /// change its player's mode directly, so Cadence takes theirs; anywhere
    /// else a mode the engine dropped (a new queue, say) is put back.
    private func followRepeatMode() {
        guard pendingStarts == 0, Date().timeIntervalSince(repeatSentAt) > 2,
              let reported = engine.reportedRepeatMode, reported != repeatMode else { return }
        #if os(iOS)
        if backend == .musicKit {
            Self.log.info("repeat changed outside Cadence: \(reported.rawValue, privacy: .public)")
            repeatMode = reported
            UserDefaults.standard.set(reported.rawValue, forKey: Self.repeatKey)
            return
        }
        #endif
        engine.repeatMode = repeatMode
        repeatSentAt = Date()
    }

    // MARK: Tempo

    /// The speed the current song should play at.
    var desiredRate: Double {
        guard let current else { return 1 }
        return rateFor?(current) ?? 1
    }

    /// Puts the engine at the current song's speed. Only while it plays:
    /// setting a speed on a paused player can start it. Apple Music can drop
    /// back to normal speed on a new song or after play, so this runs every
    /// tick; it re-sends only when the song or speed changed, or the engine
    /// has drifted (at most every 2 s, in case it won't take the speed).
    func applyRate() {
        guard pendingStarts == 0, let index, keys.indices.contains(index), engine.isPlaying else { return }
        let key = keys[index], rate = desiredRate
        if let applied = appliedRate, applied.key == key, abs(applied.rate - rate) < 0.0005 {
            guard abs(engine.rate - rate) > 0.005, Date().timeIntervalSince(applied.at) > 2 else { return }
        }
        engine.rate = rate
        appliedRate = (key, rate, Date())
    }

    private func announceSong() {
        guard let index, keys.indices.contains(index), let current, announcedKey != keys[index] else { return }
        announcedKey = keys[index]
        onSongChange?(current, following)
    }

    // MARK: Engine

    /// Gives the engine the queue as it is now, starting at `start`. Whether
    /// it then plays follows what's wanted when preparing finishes, so a
    /// pause in the meantime holds; a newer queue cancels this one.
    private func startLive(at start: Int, from position: TimeInterval = 0) {
        liveGeneration += 1
        let generation = liveGeneration
        let tracks = queue
        pendingStarts += 1
        enqueue { engine in
            defer { self.pendingStarts -= 1 }
            guard generation == self.liveGeneration else { return }
            do {
                engine.setQueue(tracks, startingAt: start)
                // A new queue can drop the player's repeat mode.
                engine.repeatMode = self.repeatMode
                self.repeatSentAt = Date()
                try await engine.prepare()
                guard generation == self.liveGeneration else { return }
                if position > 0 { engine.playbackTime = position }
                if self.wantsPlaying { try await engine.play() } else { engine.pause() }
                self.appliedRate = nil
                self.applyRate()
            } catch where start > 0 && engine.refusedStart(error) && generation == self.liveGeneration {
                // Apple Music wouldn't start partway through (it can refuse
                // a song queued twice in a row): start at the song itself,
                // without the ones before it.
                Self.log.error("the player wouldn't start at entry \(start, privacy: .public); starting there without the songs before it")
                self.dropHistory(before: start)
                self.startLive(at: 0, from: position)
            } catch {
                Self.log.error("couldn't start playing: \(error.localizedDescription, privacy: .public)")
                self.report(error.localizedDescription)
            }
        }
    }

    /// Forgets the songs before `start` (already played, or skipped past),
    /// so the queue begins with the current song.
    private func dropHistory(before start: Int) {
        guard start > 0, start <= queue.count else { return }
        let dropped = Set(keys[..<start])
        keys.removeFirst(start)
        queue.removeFirst(start)
        index = index.map { max($0 - start, 0) }
        queuedKeys.subtract(dropped)
        if let order = unshuffledKeys {
            let kept = order.indices.filter { !dropped.contains(order[$0]) }
            unshuffledKeys = kept.map { order[$0] }
            unshuffled = unshuffled.map { list in kept.map { list[$0] } }
        }
    }

    /// Runs an engine command in turn, reporting it if it fails.
    private func live(_ work: @escaping @MainActor (LiveEngine) async throws -> Void) {
        enqueue { engine in
            do {
                try await work(engine)
            } catch {
                Self.log.error("player: \(error.localizedDescription, privacy: .public)")
                self.report(error.localizedDescription)
            }
        }
    }

    /// Engine commands run one at a time, in the order they were given, on
    /// the engine of the moment they were given (switching library stops the
    /// old one, not the new).
    private func enqueue(_ work: @escaping @MainActor (LiveEngine) async -> Void) {
        let previous = commandChain, engine = self.engine
        pendingCommands += 1
        commandChain = Task { @MainActor in
            await previous?.value
            await work(engine)
            self.pendingCommands -= 1
            self.settledAt = Date()
        }
    }
}
