import CoreText
import SwiftUI

/// Heights are fractions of the screen, from the top. macOS keeps the user picture and password field near the bottom,
/// so everything ends above `fadeEnd`, or is see-through around the `login` area.
enum LockLayout {
    static let playerSize = CGSize(width: 380, height: 116)
    static let playerCenter: CGFloat = 0.665
    static let fadeStart: CGFloat = 0.74
    static let fadeEnd: CGFloat = 0.81
    /// Middle of macOS's user picture, name and password field, which are centered.
    static let loginCenter: CGFloat = 0.906
    /// How much of the art is left there. Low enough to read macOS's controls through it.
    static let loginArt: CGFloat = 0.2
    /// Under macOS's own clock, when the cover doesn't replace it.
    static let glanceBelowClock: CGFloat = 0.29
}

/// Everything on the lock screen that doesn't take clicks.
struct LockBackdropView: View {
    let model: IslandModel
    @ObservedObject var lock: LockScreenModel
    @ObservedObject var music: MusicService
    @ObservedObject var prefs: Preferences

    var body: some View {
        let size = lock.screenSize
        ZStack(alignment: .top) {
            if prefs.lockArt, let track = music.track, let art = lock.art {
                artwork(track, art, size).transition(.opacity)
            } else {
                LockGlance(model: model).padding(.top, size.height * LockLayout.glanceBelowClock).transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .animation(.easeInOut(duration: 0.5), value: lock.art)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func artwork(_ track: Track, _ art: NSImage, _ size: CGSize) -> some View {
        ZStack(alignment: .top) {
            Group {
                if let backdrop = lock.backdrop {
                    Image(nsImage: backdrop).resizable().interpolation(.high).scaledToFill()
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay(.black.opacity(0.3))
            // Solid at the top, where it stands in for macOS's clock, and never over the password field.
            .mask { if prefs.lyrics { fade } else { loginPatch(size) } }
            .clipped()

            VStack(spacing: 0) {
                LockClock(height: size.height * 0.095)
                LockGlance(model: model).padding(.top, size.height * 0.018)
                Image(nsImage: art).resizable().scaledToFill()
                    .frame(width: size.height * coverSize, height: size.height * coverSize)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                    .padding(.top, size.height * 0.022)
                if prefs.lyrics {
                    LockLyrics(track: track, lyrics: model.lyrics, fontSize: size.height * 0.026)
                        .frame(width: min(size.width * 0.6, 900), height: size.height * 0.085)
                        .padding(.top, size.height * 0.008)
                }
            }
            .padding(.top, size.height * 0.055)
        }
    }

    /// Without lyrics the cover takes their space too.
    private var coverSize: CGFloat { prefs.lyrics ? 0.27 : 0.36 }

    private var fade: some View {
        LinearGradient(stops: [.init(color: .black, location: LockLayout.fadeStart), .init(color: .clear, location: LockLayout.fadeEnd)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// The whole screen, but see-through around the login area. This window can only be above all of the lock screen,
    /// wallpaper included, so macOS's controls have to show through it. Some art stays there, so it looks like a
    /// shadow in the song's colors and not a hole.
    private func loginPatch(_ size: CGSize) -> some View {
        let clear: CGFloat = 95, radius: CGFloat = 245
        // Eased at both ends, so neither shows as a ring.
        let stops = (0...12).map { i -> Gradient.Stop in
            let x = CGFloat(i) / 12
            let left = 1 - x * x * (3 - 2 * x)
            return .init(color: .black.opacity((1 - LockLayout.loginArt) * left), location: (clear + (radius - clear) * x) / radius)
        }
        return Rectangle()
            .overlay(alignment: .top) {
                RadialGradient(stops: stops, center: .center, startRadius: 0, endRadius: radius)
                    .frame(width: radius * 2, height: radius * 2)
                    .scaleEffect(y: 0.85)
                    .offset(y: size.height * LockLayout.loginCenter - radius)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
    }
}

/// The date over a large glass-style clock. Redraws once a minute.
struct LockClock: View {
    let height: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(spacing: height * 0.13) {
                Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: height * 0.21, weight: .semibold, design: .rounded))
                    .opacity(0.9)
                let time = context.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                let shape = GlyphShape(text: time, size: height)
                let bounds = shape.bounds
                glass(shape).frame(width: bounds.width, height: bounds.height)
                    .accessibilityElement().accessibilityLabel(time)
            }
            .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
        }
    }

    /// Looks like glass, with a lit edge. Real Liquid Glass in the shape of digits took over 50 MB for a moment every minute,
    /// and shows no difference here, as the cover behind it is already blurred.
    private func glass(_ shape: GlyphShape) -> some View {
        shape.fill(.white.opacity(0.55))
            .overlay(shape.stroke(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.15), .white.opacity(0.45)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }
}

/// Text as an outline, so it can have a lit edge.
struct GlyphShape: Shape {
    private let outline: Path
    let bounds: CGRect

    init(text: String, size: CGFloat) {
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            // A run may use another font than asked for, if that one lacks a character.
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as? NSFont ?? font
            for (glyph, p) in zip(glyphs, positions) {
                guard let shape = CTFontCreatePathForGlyph(used, glyph, nil) else { continue }
                path.addPath(shape, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: p.x, ty: -p.y)) // Text runs upward.
            }
        }
        outline = Path(path)
        bounds = path.isEmpty ? .zero : path.boundingBoxOfPath
    }

    func path(in rect: CGRect) -> Path {
        outline.offsetBy(dx: rect.midX - bounds.midX, dy: rect.midY - bounds.midY)
    }
}

/// Weather, battery and headphones in one row.
struct LockGlance: View {
    let model: IslandModel
    @ObservedObject private var battery: BatteryService
    @ObservedObject private var weather: WeatherService

    init(model: IslandModel) {
        self.model = model
        battery = model.battery
        weather = model.weather
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in // For the headphones, whose battery is read on demand.
            HStack(spacing: 18) {
                if let now = weather.shown {
                    item(now.symbol, WeatherService.Conditions.degrees(now.temperature, unit: model.prefs.temperatureUnit), now.summary)
                }
                if model.prefs.showBattery, let percent = battery.percent {
                    item(battery.symbol, "\(percent)%", "Battery")
                }
                if model.prefs.airPods, let headphones = model.audioDevice.headphones() {
                    item(headphones.symbol, headphones.battery.headline.map { "\($0)%" } ?? headphones.name, headphones.name)
                }
            }
            .fixedSize()
            .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        }
    }

    private func item(_ symbol: String, _ text: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(text).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(text)")
    }
}

/// The line being sung, lighting up word by word, with the next line under it. Redraws only when a word starts.
struct LockLyrics: View {
    let track: Track
    @ObservedObject var lyrics: LyricsService
    let fontSize: CGFloat

    var body: some View {
        ZStack {
            if let sung = lyrics.sung {
                VStack(spacing: fontSize * 0.3) {
                    TimelineView(.explicit(dates(sung))) { context in
                        Text(lit(sung, at: position(at: context.date)))
                            .font(.system(size: fontSize, weight: .bold, design: .rounded))
                            .animation(.easeOut(duration: 0.2), value: context.date)
                    }
                    if let next = sung.next {
                        Text(next).font(.system(size: fontSize * 0.68, weight: .semibold, design: .rounded)).opacity(0.45)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .id(sung.start)
                .transition(.asymmetric(insertion: .offset(y: 14).combined(with: .opacity), removal: .offset(y: -14).combined(with: .opacity)))
            }
        }
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
        .animation(.easeOut(duration: 0.3), value: lyrics.sung)
    }

    private func position(at date: Date) -> TimeInterval { track.position(at: date) }

    private func dates(_ sung: SungLine) -> [Date] {
        guard track.isPlaying else { return [track.fetchedAt] }
        return [track.fetchedAt] + sung.words.map { track.fetchedAt.addingTimeInterval($0 - track.position) }
            .filter { $0 > track.fetchedAt }
    }

    private func lit(_ sung: SungLine, at position: TimeInterval) -> AttributedString {
        var result = AttributedString()
        for (i, word) in sung.text.split(separator: " ").enumerated() {
            var part = AttributedString((i == 0 ? "" : " ") + word)
            let started = i < sung.words.count && sung.words[i] <= position + 0.03
            part.foregroundColor = .white.opacity(started ? 1 : 0.4)
            result += part
        }
        return result
    }
}

/// The player, in a window of its own because it is the only part that takes clicks.
struct LockPlayerView: View {
    @ObservedObject var lock: LockScreenModel
    @ObservedObject var music: MusicService
    @ObservedObject var prefs: Preferences

    var body: some View {
        ZStack {
            if let track = music.track { card(track) }
        }
        .frame(width: LockLayout.playerSize.width, height: LockLayout.playerSize.height)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func card(_ track: Track) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return VStack(spacing: 4) {
            HStack(spacing: 10) {
                Button { prefs.lockArt.toggle() } label: {
                    Artwork(image: music.cover?.image, size: 40, radius: 8)
                }
                .buttonStyle(IslandButtonStyle())
                .help(prefs.lockArt ? "Show the wallpaper" : "Fill the screen with the cover")
                .accessibilityLabel(prefs.lockArt ? "Show the wallpaper" : "Fill the screen with the cover")
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.system(size: 14, weight: .semibold))
                    Text(track.artist).font(.system(size: 12)).opacity(0.7)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                button("backward.fill", 14, "Previous", music.previous)
                button(track.isPlaying ? "pause.fill" : "play.fill", 21, track.isPlaying ? "Pause" : "Play", music.playPause)
                button("forward.fill", 14, "Next", music.next)
            }
            ProgressRow(track: track, music: music)
        }
        .padding(.horizontal, 18)
        .frame(width: LockLayout.playerSize.width - 8, height: LockLayout.playerSize.height - 8)
        .background(glass(shape))
    }

    @ViewBuilder private func glass(_ shape: RoundedRectangle) -> some View {
        let rim = shape.strokeBorder(.white.opacity(0.18), lineWidth: 1)
        if #available(macOS 26, *) {
            shape.fill(.black.opacity(0.22)).background(Color.clear.glassEffect(.clear, in: shape)).overlay(rim)
        } else {
            shape.fill(.ultraThinMaterial).overlay(rim)
        }
    }

    private func button(_ symbol: String, _ size: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 28, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
        .accessibilityLabel(label)
    }
}
