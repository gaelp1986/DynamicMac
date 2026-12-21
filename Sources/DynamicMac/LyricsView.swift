import SwiftUI

/// The line under the song title: the artist, or the lyric being sung while there are synced lyrics.
/// It observes the lyrics on its own, so a new line redraws only this text.
struct ArtistOrLyric: View {
    let artist: String
    @ObservedObject var lyrics: LyricsService

    var body: some View {
        let line = lyrics.line
        ZStack(alignment: .leading) {
            Text(line ?? artist)
                .font(.system(size: 12, weight: line == nil ? .regular : .medium))
                .foregroundStyle(.white.opacity(line == nil ? 0.6 : 0.85))
                .lineLimit(1)
                .truncationMode(.tail)
                // A new identity per line, so each one slides in from below as the last leaves upward.
                .id(line.map { "lyric:" + $0 } ?? "artist")
                .transition(.asymmetric(insertion: .offset(y: 8).combined(with: .opacity),
                                        removal: .offset(y: -8).combined(with: .opacity)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .animation(.easeOut(duration: 0.25), value: line)
    }
}
