import AntresolKit
import SwiftUI

/// A song in a track list. Select plays it (the list decides what plays with it); long
/// press offers Play Next, Add to Queue, Add to Playlist, favourites, the playlist edits
/// of a playlist page and the album and artist pages.
struct TrackRow: View {
    /// Edits of the row's entry on a playlist page; a nil move is not offered.
    struct PlaylistEdits {
        var moveUp: (() -> Void)?
        var moveDown: (() -> Void)?
        let remove: () -> Void
    }

    enum Leading {
        /// The track number (album pages).
        case number
        /// The cover (artist, playlist and song lists).
        case cover
    }

    let track: Track
    var leading: Leading = .number
    var showsArtist = false
    var showsAlbumLink = true
    var playlistEdits: PlaylistEdits?
    let action: () -> Void

    @Environment(AudioPlayer.self) private var audio
    @Environment(PlaylistActions.self) private var playlists: PlaylistActions?
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        let starred = audio.isStarred(track)
        Button(action: action) {
            TrackRowLabel(
                track: track,
                leading: leading,
                showsArtist: showsArtist,
                isStarred: starred,
                isCurrent: audio.currentTrack?.id == track.id
            )
        }
        .buttonStyle(ListRowButtonStyle())
        .contextMenu {
            Button {
                audio.playNext([track])
            } label: {
                Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                audio.addToQueue([track])
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
            if let playlists {
                Button {
                    playlists.add([track])
                } label: {
                    Label("Add to Playlist…", systemImage: "text.badge.plus")
                }
            }
            Button {
                audio.toggleStar(track)
            } label: {
                Label(starred ? "Remove from Favorites" : "Add to Favorites", systemImage: starred ? "star.slash" : "star")
            }
            if let playlistEdits {
                if let moveUp = playlistEdits.moveUp {
                    Button(action: moveUp) {
                        Label("Move Up", systemImage: "arrow.up")
                    }
                }
                if let moveDown = playlistEdits.moveDown {
                    Button(action: moveDown) {
                        Label("Move Down", systemImage: "arrow.down")
                    }
                }
                Button(role: .destructive, action: playlistEdits.remove) {
                    Label("Remove from Playlist", systemImage: "minus.circle")
                }
            }
            if showsAlbumLink, track.albumId > 0 {
                Button {
                    openRoute(.item(Card(id: track.albumId, kind: .album, title: track.album, subtitle: track.artist, poster: track.cover)))
                } label: {
                    Label("Go to Album", systemImage: "square.stack")
                }
            }
            if track.artistId > 0 {
                Button {
                    openRoute(.item(Card(id: track.artistId, kind: .artist, title: track.artist, poster: track.cover)))
                } label: {
                    Label("Go to Artist", systemImage: "music.mic")
                }
            }
        }
    }
}

private struct TrackRowLabel: View {
    let track: Track
    let leading: TrackRow.Leading
    let showsArtist: Bool
    let isStarred: Bool
    let isCurrent: Bool

    @Environment(\.isCardFocused) private var isFocused

    var body: some View {
        HStack(spacing: 28) {
            leadingView
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: track.title)
                    .font(Theme.Typography.headline)
                    .lineLimit(1)
                if showsArtist, !secondary.isEmpty {
                    Text(verbatim: secondary)
                        .font(Theme.Typography.cardMeta)
                        .foregroundStyle(secondaryColor)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 20)
            if isStarred {
                Image(systemName: "star.fill")
                    .font(Theme.Typography.glyphMedium)
                    .foregroundStyle(isFocused ? Theme.Colors.labelInverse : Theme.Colors.orange)
                    .accessibilityLabel(Text("Favorite"))
            }
            if track.durationMs > 0 {
                Text(verbatim: PlaybackTime.clock(Double(track.durationMs) / 1000))
                    .font(Theme.Typography.meta.monospacedDigit())
                    .foregroundStyle(secondaryColor)
            }
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var leadingView: some View {
        switch leading {
        case .number:
            ZStack {
                if isCurrent {
                    Image(systemName: "waveform")
                        .font(Theme.Typography.glyphLarge)
                        .foregroundStyle(isFocused ? Theme.Colors.labelInverse : Theme.Colors.accent)
                        .symbolEffect(.variableColor.iterative, isActive: !isFocused)
                        .accessibilityLabel(Text("Now Playing"))
                } else {
                    Text(verbatim: track.trackNo > 0 ? String(track.trackNo) : "")
                        .font(Theme.Typography.meta.monospacedDigit())
                        .foregroundStyle(secondaryColor)
                }
            }
            .frame(width: 40, alignment: .leading)
        case .cover:
            CardArtwork(title: track.album.isEmpty ? track.title : track.album, paths: [track.cover], cornerRadius: Theme.Radius.thumbnail, maxPixelSize: 140, showsPlaceholderTitle: false)
                .frame(width: 64, height: 64)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous).fill(Theme.Colors.scrimStrong)
                        Image(systemName: "waveform")
                            .font(Theme.Typography.glyphLarge)
                            .foregroundStyle(Theme.Colors.label)
                            .accessibilityLabel(Text("Now Playing"))
                    }
                }
        }
    }

    private var secondary: String {
        metaLine([track.artist, leading == .cover ? track.album : ""])
    }

    private var secondaryColor: Color {
        isFocused ? Theme.Colors.labelInverse.opacity(0.65) : Theme.Colors.label2
    }
}
