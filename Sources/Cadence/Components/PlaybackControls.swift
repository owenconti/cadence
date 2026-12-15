import SwiftUI

struct Scrubber: View {
    @Environment(AppModel.self) private var model
    var tint: Color = .white

    @State private var dragFraction: Double?
    @State private var hovering = false

    var body: some View {
        let duration = max(model.player.current?.duration ?? 1, 1)
        let fraction = dragFraction ?? min(model.player.position / duration, 1)
        let engaged = hovering || dragFraction != nil

        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14))
                    Capsule().fill(tint).frame(width: max(0, width * fraction))
                    Circle()
                        .fill(.white)
                        .frame(width: 12, height: 12)
                        .shadow(color: .black.opacity(0.3), radius: 3)
                        .offset(x: width * fraction - 6)
                        .opacity(engaged ? 1 : 0)
                }
                .frame(height: engaged ? 6 : 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { dragFraction = min(max($0.location.x / width, 0), 1) }
                        .onEnded { _ in
                            if let dragFraction { model.player.seek(to: dragFraction * duration) }
                            dragFraction = nil
                        }
                )
                .onHover { h in withAnimation(.snappy(duration: 0.15)) { hovering = h } }
            }
            .frame(height: 14)

            HStack {
                Text((fraction * duration).clock)
                Spacer()
                Text("-" + (duration - fraction * duration).clock)
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(Theme.tertiary)
        }
    }
}

struct TransportControls: View {
    @Environment(AppModel.self) private var model
    var large = false

    var body: some View {
        let player = model.player
        let mainSize: CGFloat = large ? 64 : 50
        let skipSize: CGFloat = large ? 46 : 38

        // The modes on the left, the artist on the right, each side as wide
        // as the other where there's room, so ⏮ ⏯ ⏭ stay centred.
        HStack(spacing: 0) {
            HStack(spacing: large ? 4 : 0) {
                ModeButton(symbol: "shuffle", active: player.isShuffled,
                           help: player.isShuffled ? "Shuffle is on" : "Shuffle is off",
                           value: player.isShuffled ? "On" : "Off", action: player.toggleShuffle)
                ModeButton(symbol: player.repeatMode.symbol, active: player.repeatMode != .off,
                           help: player.repeatMode.title + " (⌘R)", label: "Repeat",
                           value: player.repeatMode == .off ? "Off" : player.repeatMode == .all ? "All" : "One",
                           action: player.cycleRepeat)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: large ? 22 : 4) {
                Button(action: player.previous) { Image(systemName: "backward.fill") }
                    .buttonStyle(IconButtonStyle(size: skipSize))
                Button(action: player.toggle) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: mainSize * 0.36, weight: .bold))
                        .foregroundStyle(.black)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: mainSize, height: mainSize)
                        .background(Circle().fill(.white))
                        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                }
                .buttonStyle(PressableStyle())
                .help("Play / Pause (Space)")
                Button(action: player.next) { Image(systemName: "forward.fill") }
                    .buttonStyle(IconButtonStyle(size: skipSize))
            }
            .fixedSize()
            Button {
                if let track = player.current { model.openArtist(id: track.artistID, name: track.artistName) }
            } label: {
                Image(systemName: "person.fill")
            }
            .buttonStyle(IconButtonStyle(size: 34))
            .help("Go to artist")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// A playback mode's button (shuffle, repeat): accent-coloured, with a dot
/// under it, while on.
private struct ModeButton: View {
    let symbol: String
    let active: Bool
    let help: String
    var label: String?
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(IconButtonStyle(size: 34, active: active))
        .overlay(alignment: .bottom) {
            if active {
                Circle().fill(Theme.accent).frame(width: 4, height: 4).offset(y: 3)
            }
        }
        .help(help)
        .modifier(OptionalLabel(label: label))
        .accessibilityValue(value)
    }
}

private struct OptionalLabel: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label { content.accessibilityLabel(label) } else { content }
    }
}

/// Color wash behind the whole window, tinted by whatever is playing.
struct AmbientBackground: View {
    @Environment(AppModel.self) private var model
    var intensity: Double = 0.32

    var body: some View {
        let palette = model.player.current?.artwork.palette ?? Palette(primary: Theme.accent.opacity(0.5), secondary: Color(hex: 0x3A0CA3))
        ZStack {
            Theme.canvas
            RadialGradient(colors: [palette.primary.opacity(intensity), .clear], center: .topTrailing, startRadius: 0, endRadius: 900)
            RadialGradient(colors: [palette.secondary.opacity(intensity * 0.9), .clear], center: .bottomLeading, startRadius: 0, endRadius: 800)
        }
        .animation(.easeInOut(duration: 1.4), value: model.player.current?.id)
        .ignoresSafeArea()
    }
}
