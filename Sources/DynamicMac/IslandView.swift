import SwiftUI

/// Black shape whose top corners flare into the screen edge, like the real notch.
struct NotchShape: Shape {
    var flare: CGFloat
    var radius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(flare, radius) }
        set { flare = newValue.first; radius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX - flare, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + flare), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + radius, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - radius), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + flare))
        p.addQuadCurve(to: CGPoint(x: r.maxX + flare, y: r.minY), control: CGPoint(x: r.maxX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Black, or Liquid Glass when the user picks it. Glass whenever the island shows something, open or closed.
/// With nothing to show it stays black: it then sits exactly on the notch, and glass would outline it all the time.
struct IslandBackground: View {
    let shape: NotchShape
    let expanded: Bool
    /// Open, or closed with something beside the notch.
    let showing: Bool
    let glass: Bool
    let transparency: Double

    var body: some View {
        let showGlass = showing && glass
        ZStack {
            shape.fill(.black)
                .opacity(showGlass ? 0 : 1)
                .shadow(color: .black.opacity(expanded && !showGlass ? 0.45 : 0), radius: 12, y: 4)
            if showGlass {
                glassLayer.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showGlass)
    }

    /// Three stretches of the slider:
    /// frosted (Apple's regular glass under a dark tint), clear (Apple's clear glass, which still bends and softens
    /// what is behind it), and see-through (no blur at all, so the screen behind stays readable, just a light tint).
    @ViewBuilder private var glassLayer: some View {
        let t = min(max(transparency, 0), 1)
        // A thin lit edge, so the island still reads as a surface when it is nearly invisible.
        let rim = shape.stroke(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.15)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 1)
        if t >= 0.7 {
            let tint = Color.black.opacity(0.2 - (t - 0.7) / 0.3 * 0.14) // 20% down to 6%.
            shape.fill(tint)
                .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.08), .clear], startPoint: .top, endPoint: .bottom)))
                .overlay(rim)
        } else {
            let clear = t >= 0.4
            let tint = Color.black.opacity(clear ? 0.25 - (t - 0.4) / 0.3 * 0.15 : 0.8 - t / 0.4 * 0.5)
            if #available(macOS 26, *) {
                shape.fill(tint).glassEffect(clear ? .clear : .regular, in: shape).overlay(rim)
            } else {
                shape.fill(clear ? .ultraThinMaterial : .regularMaterial).overlay(shape.fill(tint)).overlay(rim)
            }
        }
    }

    /// With little tint, bright windows show through, so the island's text gets a shadow to stay readable.
    static func textShadow(glass: Bool, showing: Bool, transparency: Double) -> Double {
        guard glass, showing else { return 0 }
        return min(max((transparency - 0.4) * 1.2, 0), 0.65)
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var music: MusicService
    @ObservedObject var countdown: CountdownService
    @ObservedObject var battery: BatteryService
    @ObservedObject var calendar: CalendarService
    @ObservedObject var claude: ClaudeService

    var body: some View {
        let size = model.size
        let shape = NotchShape(flare: model.expanded ? 12 : 5, radius: model.expanded ? 26 : 10)
        ZStack(alignment: .top) {
            IslandBackground(shape: shape, expanded: model.expanded, showing: model.expanded || model.compact != .none,
                             glass: model.prefs.islandStyle == "glass", transparency: model.prefs.glassTransparency)
            ZStack(alignment: .top) {
                if model.expanded {
                    Group { if model.dropping { 
                        DropContent(drop: model.drop, shelf: model.shelf, showsAirDrop: model.prefs.airDrop, showsShelf: model.prefs.shelf,
                                    notchHeight: model.notchSize.height)
                        } else { expandedContent } }
                        .frame(width: size.width, height: size.height)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.85, anchor: .top)),
                            removal: .opacity.animation(.easeOut(duration: 0.1))))
                } else {
                    compactContent
                        .frame(width: size.width, height: size.height)
                        // Appears once the open view is gone, so the two never overlap.
                        .transition(.asymmetric(
                            insertion: .opacity.animation(.easeIn(duration: 0.15).delay(0.15)),
                            removal: .opacity.animation(.easeOut(duration: 0.08))))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .shadow(color: .black.opacity(IslandBackground.textShadow(glass: model.prefs.islandStyle == "glass",
                                                                     showing: model.expanded || model.compact != .none,
                                                                     transparency: model.prefs.glassTransparency)),
                    radius: 2, y: 0.5)
            .clipShape(shape) // Nothing may show outside the black while it shrinks.
        }
        .frame(width: size.width, height: size.height)
        .clipShape(Rectangle().inset(by: -30))
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.compact)
        // A row coming or going while open (Claude Code starting, a switch in Settings) resizes smoothly too.
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: model.rows)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Compact — content sits either side of the notch

    private var compactContent: some View {
        HStack(spacing: 0) {
            switch model.compact {
            case .none:
                EmptyView()
            case .level:
                LevelCompact(levels: model.levels)
            case .power:
                Image(systemName: battery.isPluggedIn ? "bolt.fill" : "bolt.slash.fill")
                    .foregroundStyle(battery.isPluggedIn ? .green : .orange)
                Spacer()
                Text("\(battery.percent ?? 0)%")
            case .countdown:
                Image(systemName: countdown.isPaused ? "pause.fill" : timerSymbol)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(timerColor) // Own font: see timerRow.
                Spacer()
                CountdownText(countdown: countdown).foregroundStyle(timerColor)
            case .calendar:
                CalendarCompact(calendar: calendar)
            case .claude:
                ClaudeCompact(claude: claude)
            case .audioDevice:
                AudioDeviceCompact(service: model.audioDevice, notchHeight: model.notchSize.height)
            case .download:
                DownloadCompact(downloads: model.downloads)
            case .update:
                UpdateCompact(version: model.updates.notice)
            case .capture:
                CaptureCompact(service: model.capture)
            case .music:
                Artwork(image: music.cover?.image, size: 20, radius: 5)
                Spacer()
                EqualizerBars(colors: music.cover?.colors ?? [.pink, .purple]).frame(width: 18, height: 13)
            }
        }
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .padding(.horizontal, 11)
    }

    // MARK: Expanded

    private var expandedContent: some View {
        VStack(spacing: 0) {
            HStack {
                if let change = model.levels.change {
                    LevelHeader(change: change).transition(.opacity)
                } else {
                    // Left of the notch there is no room for the weather and the month.
                    ViewThatFits(in: .horizontal) {
                        dateAndWeather(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
                        dateAndWeather(.dateTime.weekday(.abbreviated).day())
                        dateAndWeather(.dateTime.day())
                    }
                    .frame(width: (IslandModel.expandedWidth - 44 - model.notchSize.width) / 2 - 4, alignment: .leading)
                }
                Spacer()
                if model.prefs.capture, model.capture.current.isActive { CaptureIcons(capture: model.capture.current).padding(.trailing, 4) }
                if model.prefs.showBattery, let percent = battery.percent {
                    Text("\(percent)%")
                    Image(systemName: battery.symbol).foregroundStyle(battery.isPluggedIn ? .green : .white)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.75))
            .frame(height: model.notchSize.height)

            // IslandModel.rows decides what shows and IslandModel.size adds up the same heights.
            let rows = model.rows
            ForEach(rows, id: \.self) { row in
                if row != rows.first {
                    Divider().overlay(.white.opacity(0.12)).padding(.vertical, 6)
                }
                expandedRow(row).frame(height: IslandModel.height(of: row))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
    }

    private func dateAndWeather(_ format: Date.FormatStyle) -> some View {
        HStack {
            Text(Date(), format: format)
            WeatherGlance(weather: model.weather)
        }
        .fixedSize()
    }

    @ViewBuilder private func expandedRow(_ row: IslandModel.Row) -> some View {
        switch row {
        case .music: musicRow
        case .claude: ClaudeRow(claude: claude)
        case .downloads: DownloadRow(downloads: model.downloads)
        case .clipboard: ClipboardRow(clipboard: model.clipboard)
        case .shelf: ShelfRow(shelf: model.shelf)
        case .calendar: CalendarRow(calendar: calendar)
        case .timer: timerRow
        }
    }

    @ViewBuilder private var musicRow: some View {
        if let track = music.track {
            HStack(spacing: 14) {
                Button(action: music.openPlayer) {
                    Artwork(image: music.cover?.image, size: 64, radius: 12)
                        .overlay(alignment: .bottomTrailing) { // Which app is playing, like Control Center.
                            if let icon = track.app.icon {
                                Image(nsImage: icon).resizable().frame(width: 22, height: 22).offset(x: 5, y: 5)
                            }
                        }
                }
                    .buttonStyle(IslandButtonStyle())
                    .help("Open \(track.app.name)")
                    .modifier(SwipeNudge(swipe: model.swipe))
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    ArtistOrLyric(artist: track.artist, lyrics: model.lyrics)
                    ProgressRow(track: track, music: music)
                }
                HStack(spacing: 12) {
                    iconButton("backward.fill", size: 14, label: "Previous", action: music.previous)
                    iconButton(track.isPlaying ? "pause.fill" : "play.fill", size: 22,
                               label: track.isPlaying ? "Pause" : "Play", action: music.playPause)
                    iconButton("forward.fill", size: 14, label: "Next", action: music.next)
                }
            }
        } else {
            HStack(spacing: 14) {
                Artwork(image: nil, size: 64, radius: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text(music.isUnavailable ? "Now Playing unavailable" : "Nothing playing")
                        .font(.system(size: 14, weight: .semibold))
                    Text(music.isUnavailable
                         ? "macOS is not sharing what's playing right now"
                         : "Play music or a video in any app or browser")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                if !music.isUnavailable {
                    Button("Open Music", action: music.openPlayer).buttonStyle(IslandButtonStyle(pill: true))
                }
            }
        }
    }

    private var isBreak: Bool { countdown.phase == .shortBreak || countdown.phase == .longBreak }
    private var timerSymbol: String { countdown.phase == nil ? "timer" : isBreak ? "cup.and.saucer.fill" : "brain.head.profile" }
    private var timerColor: Color { isBreak ? .green : .orange }

    /// "Focus 2 of 4 · 50m today"
    private var phaseLabel: String? {
        let today = countdown.focusedToday > 0 ? " · \(CountdownService.duration(countdown.focusedToday)) today" : ""
        switch countdown.phase {
        case .focus: return "Focus \(countdown.roundsDone + 1) of \(CountdownService.rounds)" + today
        case .shortBreak: return "Break" + today
        case .longBreak: return "Long break" + today
        case nil: return nil
        }
    }

    private var timerRow: some View {
        HStack(spacing: 8) {
            // Needs a font of its own: with the row's, SwiftUI draws it white.
            Image(systemName: timerSymbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(timerColor)
            if countdown.isActive {
                CountdownText(countdown: countdown)
                    .font(.system(size: 18, weight: .semibold).monospacedDigit())
                    .foregroundStyle(timerColor)
                if let phaseLabel {
                    Text(phaseLabel).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Button(countdown.isPaused ? "Resume" : "Pause", action: countdown.togglePause)
                if countdown.phase != nil {
                    Button("Skip", action: countdown.skip).help(isBreak ? "End the break" : "Go to the break. This round won't count")
                }
                Button(countdown.phase == nil ? "Cancel" : "End", action: countdown.cancel)
            } else {
                Text(countdown.justFinished ? "Time's up!" : "Timer")
                    .foregroundStyle(countdown.justFinished ? .orange : .white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Button("Focus", action: countdown.startFocus)
                    .help(countdown.focusedToday > 0 ? "\(CountdownService.duration(countdown.focusedToday)) of focus today" : "Focus rounds with breaks")
                ForEach(CountdownService.presets, id: \.self) { minutes in
                    Button("\(minutes)m") { countdown.start(seconds: Double(minutes) * 60) }
                }
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .buttonStyle(IslandButtonStyle(pill: true))
    }

    private func iconButton(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 26, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
        .accessibilityLabel(label)
    }
}

// MARK: - Pieces

struct IslandButtonStyle: ButtonStyle {
    var pill = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, pill ? 10 : 0)
            .padding(.vertical, pill ? 5 : 0)
            .background(Capsule().fill(.white.opacity(pill ? 0.14 : 0)))
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct Artwork: View {
    let image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        ZStack {
            face
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .id(image.map(ObjectIdentifier.init))
                .transition(.coverFlip)
        }
        .frame(width: size, height: size)
        .animation(.linear(duration: CoverFlip.half * 2), value: image)
    }

    @ViewBuilder private var face: some View {
        if let image {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            ZStack {
                LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .semibold))
            }
        }
    }
}

/// One face of a card turning around its vertical axis. Edge-on, at 90 degrees, it can't be seen.
struct CoverFlip: ViewModifier {
    static let half = 0.14
    var angle: Double

    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
    }
}

extension AnyTransition {
    /// Right to left: the old cover turns edge-on, then the new one finishes the turn.
    static var coverFlip: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: CoverFlip(angle: 90), identity: CoverFlip(angle: 0))
                .animation(.easeOut(duration: CoverFlip.half).delay(CoverFlip.half)),
            removal: .modifier(active: CoverFlip(angle: -90), identity: CoverFlip(angle: 0))
                .animation(.easeIn(duration: CoverFlip.half)))
    }
}

/// Core Animation runs these bars outside the app, so they cost almost no CPU here.
struct EqualizerBars: NSViewRepresentable {
    let colors: [Color]

    func makeNSView(context: Context) -> EqualizerView { EqualizerView() }
    func updateNSView(_ view: EqualizerView, context: Context) { view.colors = colors.map { NSColor($0).cgColor } }
}

final class EqualizerView: NSView {
    private let bars = (0..<4).map { _ in CALayer() }

    /// Each bar gets one solid color, blended from first to last. A gradient behind a mask costs more to draw.
    var colors: [CGColor] = [] {
        didSet {
            guard colors != oldValue, let first = colors.first.flatMap(NSColor.init(cgColor:)),
                  let last = colors.last.flatMap(NSColor.init(cgColor:)) else { return }
            for (i, bar) in bars.enumerated() {
                let fraction = CGFloat(i) / CGFloat(bars.count - 1)
                bar.backgroundColor = (first.blended(withFraction: fraction, of: last) ?? first).cgColor
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        bars.forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let gap: CGFloat = 2
        let width = (bounds.width - gap * CGFloat(bars.count - 1)) / CGFloat(bars.count)
        for (i, bar) in bars.enumerated() {
            bar.frame = CGRect(x: CGFloat(i) * (width + gap), y: 0, width: width, height: bounds.height)
            bar.cornerRadius = width / 2
        }
        CATransaction.commit()
        animate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() }
    }

    private func animate() {
        let patterns: [[CGFloat]] = [[0.3, 0.8, 0.45, 1, 0.3], [0.9, 0.4, 1, 0.55, 0.9],
                                     [0.5, 1, 0.35, 0.75, 0.5], [0.8, 0.35, 0.7, 0.3, 0.8]]
        for (i, bar) in bars.enumerated() {
            let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
            animation.values = patterns[i].map { $0 * bounds.height }
            animation.duration = 1.1 + Double(i) * 0.17
            animation.calculationMode = .cubic
            animation.repeatCount = .infinity
            // Plenty for tiny bars, and far less drawing than the display's full rate.
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
            animation.isRemovedOnCompletion = false
            bar.add(animation, forKey: "bounce")
        }
    }
}

struct CountdownText: View {
    @ObservedObject var countdown: CountdownService

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            Text(clock(countdown.remaining(at: context.date).rounded(.up)))
        }
    }
}

struct ProgressRow: View {
    let track: Track
    @ObservedObject var music: MusicService

    var body: some View {
        let dragged = music.scrub
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let position = dragged.map { $0 * track.duration } ?? track.position(at: context.date)
            HStack(spacing: 6) {
                Text(clock(position))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.2))
                        Capsule().fill(.white)
                            .frame(width: track.duration > 0 ? geo.size.width * position / track.duration : 0)
                    }
                    .frame(height: dragged == nil ? 4 : 7)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(scrub(width: geo.size.width))
                    .animation(.easeOut(duration: 0.15), value: dragged == nil)
                }
                .frame(height: 18) // Taller than the line, so it is easy to grab.
                Text(track.duration > 0 ? clock(track.duration) : "--:--") // Live streams have no end.
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.white.opacity(dragged == nil ? 0.6 : 1))
        }
        .onDisappear { music.scrub = nil }
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard track.duration > 0, width > 0 else { return }
                music.scrub = min(max(0, value.location.x / width), 1)
            }
            .onEnded { _ in music.finishScrub() }
    }
}

private func clock(_ seconds: TimeInterval) -> String {
    let s = wholeSeconds(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

/// For showing a duration: Int() traps on NaN, infinity and anything past Int's range, and players,
/// web pages and the Claude Code state files can all send odd numbers. Capped just under 1000 hours.
func wholeSeconds(_ seconds: TimeInterval) -> Int {
    seconds.isFinite ? Int(min(max(0, seconds), 3_599_999)) : 0
}
