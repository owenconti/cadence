import SwiftUI

/// Always-visible right column: what's playing, controls, and the queue.
struct NowPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            Group {
                if let track = model.player.current {
                    playing(track, compact: geo.size.height < 900)
                } else {
                    EmptyNote(symbol: "play.circle", title: "Nothing playing", message: "Pick a playlist, an album, or an artist and it'll show up here.")
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 1) }
    }

    private func playing(_ track: TrackItem, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                PlayingFrom()
                Spacer(minLength: 8)
                AddToPlaylistButton(track: track, size: 28)
                NowPlayingMenuButton(track: track, size: 28)
                CrossfadeMenu(size: 28)
                Button(action: model.toggleNowPlayingMode) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(IconButtonStyle(size: 28))
                .help("Now Playing (⇧⌘F)")
            }

            if compact {
                HStack(spacing: 14) {
                    ArtworkView(source: track.artwork, cornerRadius: 10, resolution: 200)
                        .frame(width: 76, height: 76)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                        .contextMenu { TrackMenu(track: track, playing: true) }
                    titles(track)
                }
            } else {
                ArtworkView(source: track.artwork, cornerRadius: 16, resolution: 640)
                    .shadow(color: track.artwork.palette.primary.opacity(0.35), radius: 30, y: 14)
                    .contextMenu { TrackMenu(track: track, playing: true) }
                titles(track)
            }

            Scrubber()
            TransportControls()
            TempoControl()
                .frame(maxWidth: .infinity)

            if let notice = model.player.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                    .transition(.opacity)
            }
            QueueHeader()
            UpNextList()
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 22)
        .padding(.top, Theme.titlebarInset)
        .animation(.smooth(duration: 0.35), value: track.id)
    }

    private func titles(_ track: TrackItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // Right-click (or long-press) the artwork or title for the
            // song's menu. Not the whole block: on iPad a context menu takes
            // the taps of the buttons inside it.
            Text(track.title)
                .font(.display(19, .bold))
                .lineLimit(2)
                .contentTransition(.opacity)
                .contextMenu { TrackMenu(track: track, playing: true) }
            Button(track.artistName) { model.openArtist(id: track.artistID, name: track.artistName) }
                .buttonStyle(LinkButtonStyle())
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .help("Go to \(track.artistName)")
            if !track.albumTitle.isEmpty {
                Button(track.albumTitle) { model.openAlbum(of: track) }
                    .buttonStyle(LinkButtonStyle(color: Theme.tertiary))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .help("Go to \(track.albumTitle)")
            }
        }
    }
}

/// "Playing from playlist" and its name, which opens it.
struct PlayingFrom: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let source = model.player.source {
            VStack(alignment: .leading, spacing: 4) {
                // Shorter when the header's buttons leave it little room
                // (a narrow Now panel), rather than wrapping.
                let label = source.label.uppercased()
                ViewThatFits(in: .horizontal) {
                    Text("PLAYING FROM \(label)").eyebrow().lineLimit(1)
                    Text("FROM \(label)").eyebrow().lineLimit(1)
                    Text(label).eyebrow().lineLimit(1)
                }
                if canOpen(source) {
                    Button { model.open(source) } label: {
                        HStack(spacing: 4) {
                            Text(source.title).lineLimit(1)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        }
                    }
                    .buttonStyle(LinkButtonStyle())
                    .font(.system(size: 13, weight: .semibold))
                } else {
                    Text(source.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
        } else {
            Text("NOW PLAYING").eyebrow()
        }
    }

    private func canOpen(_ source: QueueSource) -> Bool {
        switch source.kind {
        case .album: source.route != nil
        case .playlist: source.route != nil || model.playlists.contains { $0.id == source.id }
        default: true
        }
    }
}

struct QueueHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Text("UP NEXT").eyebrow()
            Spacer()
            Text(summary).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    private var summary: String {
        let player = model.player
        let count = player.upNext.count
        let songs = count == 1 ? "1 song" : "\(count) songs"
        return switch player.repeatMode {
        case .off: songs
        case .all: player.queue.count > 1 ? "\(songs), then repeats" : "Repeating"
        case .one: "Repeating this song"
        }
    }
}

/// Up Next: drag a song to move it, and remove one with its ✕ (on hover),
/// its right-click or long-press menu, or a swipe. Shuffled, the songs you
/// queued come first, then the rest in the order they'll play. Under Repeat
/// All, the songs the queue starts over with follow, under their own label.
struct UpNextList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        let upcoming = player.upNext
        let queue = player.queue
        let looped = player.repeatsNext.map { (index: $0, key: player.keys[$0]) }
        if upcoming.isEmpty, looped.isEmpty {
            switch player.repeatMode {
            case .off:
                EmptyNote(symbol: "text.append", title: "Queue is empty", message: "Use “Play Next” or “Add to Queue” on any song.")
            case .all, .one:
                EmptyNote(symbol: player.repeatMode.symbol, title: "Repeating this song",
                          message: "It plays again when it ends. Use “Play Next” or “Add to Queue” on any song.")
            }
        } else {
            let rows = player.shownUpNext
            // By queue entry: the same song can be queued twice.
            let entries = rows.enumerated().map { (place: $0.offset, index: $0.element, key: player.keys[$0.element]) }
            List {
                ForEach(entries, id: \.key) { entry in
                    // SwiftUI can still request old rows after play replaces the queue.
                    // This slice keeps their tracks and original queue indices together.
                    QueueRow(track: upcoming[entry.index], queueIndex: entry.index, place: entry.place)
                        .upNextRow()
                }
                .onMove { player.moveUpNext(fromOffsets: $0, toOffset: $1) }
                .onDelete { player.removeUpNext(atOffsets: $0) }
                if !looped.isEmpty {
                    Label("THEN FROM THE START", systemImage: "repeat")
                        .labelStyle(EyebrowLabelStyle())
                        .padding(.leading, 8)
                        .padding(.top, upcoming.isEmpty ? 4 : 14)
                        .padding(.bottom, 6)
                        .upNextRow()
                        .moveDisabled(true)
                        .deleteDisabled(true)
                    ForEach(looped, id: \.key) { entry in
                        QueueRow(track: queue[entry.index], queueIndex: entry.index, place: nil)
                            .upNextRow()
                            .moveDisabled(true)
                            .deleteDisabled(true)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .environment(\.defaultMinListRowHeight, 0)
            .padding(.vertical, 6)
            #if os(macOS)
            // A Mac list insets its rows on both sides; this lines them up
            // with the header, as before it was a list.
            .padding(.horizontal, -8)
            #endif
        }
    }
}

private extension View {
    /// A list row drawn as the panel's own: no inset, separator or background.
    func upNextRow() -> some View {
        listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct QueueRow: View {
    @Environment(AppModel.self) private var model
    let track: TrackItem
    let queueIndex: Int
    /// Its place in Up Next as listed; nil for a song that plays again once
    /// the queue starts over (Repeat All), which can't be moved or removed.
    let place: Int?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ArtworkView(source: track.artwork, cornerRadius: 5, resolution: 80)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).font(.system(size: 12.5, weight: .medium))
                Text(track.artistName).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            ZStack(alignment: .trailing) {
                Text(track.duration.clock).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.tertiary)
                    .opacity(hovering && place != nil ? 0 : 1)
                if hovering, place != nil {
                    RemoveFromUpNext(title: track.title) { remove() }
                }
            }
            .frame(width: 32, alignment: .trailing)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.card : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.player.jump(toQueueIndex: queueIndex) }
        .contextMenu {
            Button("Play Now", systemImage: "play.fill") { model.player.jump(toQueueIndex: queueIndex) }
            if let place, place > 0 {
                Button("Move to Top", systemImage: "arrow.up.to.line") {
                    model.player.moveUpNext(fromOffsets: [place], toOffset: 0)
                }
            }
            if place != nil {
                Button("Remove from Up Next", systemImage: "minus.circle", role: .destructive) { remove() }
            }
            Divider()
            TrackMenu(track: track)
        }
    }

    private func remove() {
        guard let place else { return }
        model.player.removeUpNext(atOffsets: [place])
    }
}

/// A queued song's ✕: its whole square takes the click, lit under the pointer.
private struct RemoveFromUpNext: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovering ? Theme.cardHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Remove from Up Next")
        .accessibilityLabel("Remove \(title) from Up Next")
    }
}

/// A small heading inside Up Next: icon and text in the eyebrow style.
private struct EyebrowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 9, weight: .bold))
            configuration.title
        }
        .eyebrow()
    }
}
