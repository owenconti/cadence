import SwiftUI

struct TrackRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.queueSource) private var source
    let track: TrackItem
    var number: Int?
    /// The list this row belongs to; playing a row queues the whole list.
    let context: [TrackItem]
    var showArtwork = true
    var showAlbum = true

    @State private var hovering = false
    #if os(macOS)
    private static let menuAlways = false
    #else
    private static let menuAlways = true
    #endif

    /// The playing song, and, if this list has it more than once, the very
    /// copy that's playing.
    private var isCurrent: Bool {
        guard model.player.current?.id == track.id else { return false }
        guard let row = rowIndex, context.filter({ $0.id == track.id }).count > 1 else { return true }
        return context[..<row].filter { $0.id == track.id }.count == model.player.currentCopy
    }

    /// This row's place in `context`.
    private var rowIndex: Int? {
        number.map { $0 - 1 }.flatMap { context.indices.contains($0) && context[$0].id == track.id ? $0 : nil }
    }

    var body: some View {
        HStack(spacing: 14) {
            leading.frame(width: Self.numberWidth(for: context.count))

            if showArtwork {
                ArtworkView(source: track.artwork, cornerRadius: 5, resolution: 96)
                    .frame(width: 38, height: 38)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isCurrent ? Theme.accent : Theme.text)
                    if track.isExplicit { ExplicitBadge() }
                }
                Text(track.artistName)
                    .foregroundStyle(Theme.secondary)
                    .font(.system(size: 12))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if showAlbum {
                Button(track.albumTitle) { model.openAlbum(of: track) }
                    .buttonStyle(LinkButtonStyle())
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // A Menu is a full AppKit control, so on the Mac only the hovered
            // row has one. A phone has no hover, so every row does.
            // A ZStack, not a Group: the column keeps its width with no menu
            // in it, so hovering doesn't shift the row.
            ZStack {
                if hovering || Self.menuAlways {
                    TrackMenuButton(track: track)
                }
            }
            .frame(width: TrackMenuButton.size)

            Text(track.duration.clock)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.tertiary)
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering ? Theme.card : (isCurrent ? Theme.accent.opacity(0.07) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // The row plays on a single click or tap; embedded controls keep their actions.
        .onTapGesture(perform: play)
        .contextMenu { TrackMenu(track: track) }
    }

    @ViewBuilder
    private var leading: some View {
        if hovering {
            Button(action: isCurrent ? model.player.toggle : play) {
                Image(systemName: isCurrent && model.player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.text)
                    // The whole cell, not just the glyph's pixels.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(height: 38)
        } else if isCurrent {
            EqualizerBars(active: model.player.isPlaying)
        } else if let number {
            Text("\(number)")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.tertiary)
        }
    }

    /// The number column, wide enough for the list's longest number on one
    /// line (three digits from song 100).
    static func numberWidth(for count: Int) -> CGFloat {
        max(24, CGFloat(String(count).count) * 8.5 + 2)
    }

    private func play() {
        // The row's own place in the list: a playlist can hold a song twice.
        let index = rowIndex ?? context.firstIndex(of: track) ?? 0
        model.play(context.isEmpty ? [track] : context, startAt: index, from: source)
    }
}

/// A song row's ⋯ menu. Its whole square takes the click (a plain menu's is
/// only the dots' pixels, so a near miss played the song instead), and it
/// lights up under the pointer.
struct TrackMenuButton: View {
    static let size: CGFloat = 32
    let track: TrackItem
    @State private var hovering = false

    var body: some View {
        Menu {
            TrackMenu(track: track)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: Self.size, height: Self.size)
                .background(Circle().fill(hovering ? Theme.cardHover : .clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityLabel("More for \(track.title)")
    }
}

struct TrackMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.queueSource) private var source
    let track: TrackItem
    /// The song that's playing, in Now Playing: no Play Next or Add to Queue,
    /// which would only queue it again.
    var playing = false

    var body: some View {
        if !playing {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { model.player.playNext(track) }
            Button("Add to Queue", systemImage: "text.append") { model.player.addToQueue(track) }
        }
        AddToPlaylistMenu(track: track)
        // On one of My Playlists' pages.
        if case .playlist(let playlist)? = source?.route, playlist.isCadence {
            Button("Remove from Playlist", systemImage: "minus.circle") { model.remove(track, from: playlist) }
        }
        Divider()
        Button("Go to Artist", systemImage: "person") { model.openArtist(id: track.artistID, name: track.artistName) }
        if !track.albumTitle.isEmpty {
            Button("Go to Album", systemImage: "square.stack") { model.openAlbum(of: track) }
        }
        Button(track.isExplicit ? "Clean & Other Versions" : "Other Versions", systemImage: "square.on.square") {
            model.openVersions(of: track)
        }
    }
}

/// The playing song's ⋯ menu, a round button for Now Playing's header (the
/// Now panel, the full-window player, the phone): Add to Playlist, Go to
/// Artist and Album, and Other Versions, as on a song row.
struct NowPlayingMenuButton: View {
    let track: TrackItem
    var size: CGFloat = 40

    var body: some View {
        Menu { TrackMenu(track: track, playing: true) } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(Theme.text)
                .frame(width: size, height: size)
                .background(Circle().fill(.ultraThinMaterial))
                .contentShape(Circle())
        }
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .fixedSize()
        .help("More for This Song")
        .accessibilityLabel("More for “\(track.title)”")
    }
}

struct TrackListHeader: View {
    var showArtwork = true
    var showAlbum = true
    /// How many songs the list has, for the number column's width.
    var count = 0

    var body: some View {
        HStack(spacing: 14) {
            Text("#").frame(width: TrackRow.numberWidth(for: count))
            if showArtwork { Color.clear.frame(width: 38, height: 1) }
            Text("TITLE").frame(maxWidth: .infinity, alignment: .leading)
            if showAlbum { Text("ALBUM").frame(maxWidth: .infinity, alignment: .leading) }
            Color.clear.frame(width: TrackMenuButton.size, height: 1)
            Image(systemName: "clock").frame(width: 40, alignment: .trailing)
        }
        .eyebrow()
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}
