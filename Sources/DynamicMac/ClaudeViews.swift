import SwiftUI

extension Color {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
}

/// The Claude Code row of the open island: project, what it is doing, time and tokens, and an activity bar.
struct ClaudeRow: View {
    @ObservedObject var claude: ClaudeService

    var body: some View {
        if let session = claude.shown {
            HStack(spacing: 10) {
                ClaudeIcon(phase: session.phase).frame(width: 16)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(session.project.isEmpty ? "Claude Code" : session.project).lineLimit(1)
                        if claude.activeCount > 1 {
                            Text("+\(claude.activeCount - 1)").foregroundStyle(.white.opacity(0.5))
                                .help("\(claude.activeCount) sessions are working")
                        }
                        Spacer(minLength: 6)
                        ClaudeStatus(session: session)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    switch session.phase {
                    case .working:
                        ActivityBar().frame(height: 3)
                    case .waiting:
                        Capsule().fill(Color.orange.opacity(0.8)).frame(height: 3)
                    case .done:
                        Capsule().fill(Color.green.opacity(0.8)).frame(height: 3)
                    }
                }
            }
            .font(.system(size: 12, weight: .semibold))
        }
    }
}

/// "Running Bash · 2:13 · 3.4k tokens", "Needs your OK", or "Done in 2m 13s · 3.4k tokens".
private struct ClaudeStatus: View {
    let session: ClaudeService.Session

    var body: some View {
        switch session.phase {
        case .working:
            TimelineView(.periodic(from: session.startedAt, by: 1)) { context in
                Text(([session.tool.map { "Running \($0)" } ?? "Thinking", clock(context.date.timeIntervalSince(session.startedAt))]
                      + tokens).joined(separator: " · "))
            }
        case .waiting:
            Text("Needs your OK").foregroundStyle(.orange)
        case .done:
            Text((["Done in " + duration((session.finishedAt ?? session.updatedAt).timeIntervalSince(session.startedAt))] + tokens)
                .joined(separator: " · "))
        }
    }

    private var tokens: [String] {
        guard session.tokens > 0 else { return [] }
        let count = session.tokens >= 1000 ? String(format: "%.1fk", Double(session.tokens) / 1000) : "\(session.tokens)"
        return ["\(count) tokens"]
    }
}

/// Beside the notch: the Claude mark, then the elapsed time, a hand when it needs you, or a check when done.
struct ClaudeCompact: View {
    @ObservedObject var claude: ClaudeService

    var body: some View {
        if let session = claude.shown {
            ClaudeIcon(phase: session.phase)
            Spacer()
            switch session.phase {
            case .working:
                TimelineView(.periodic(from: session.startedAt, by: 1)) { context in
                    Text(clock(context.date.timeIntervalSince(session.startedAt)))
                }
                .foregroundStyle(Color.claude)
            case .waiting:
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
    }
}

private struct ClaudeIcon: View {
    let phase: ClaudeService.Phase

    var body: some View {
        Image(systemName: "asterisk")
            .font(.system(size: 13, weight: .heavy))
            .foregroundStyle(Color.claude)
            .symbolEffect(.pulse, isActive: phase == .waiting)
    }
}

private func duration(_ seconds: TimeInterval) -> String {
    let s = wholeSeconds(seconds)
    return s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s"
}

private func clock(_ seconds: TimeInterval) -> String {
    let s = wholeSeconds(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

/// A glow sweeping along a thin track. Core Animation runs it outside the app, like the equalizer bars.
struct ActivityBar: NSViewRepresentable {
    func makeNSView(context: Context) -> ActivityBarView { ActivityBarView() }
    func updateNSView(_ view: ActivityBarView, context: Context) {}
}

final class ActivityBarView: NSView {
    private let track = CALayer()
    private let glow = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        track.backgroundColor = NSColor(Color.claude).withAlphaComponent(0.25).cgColor
        let color = NSColor(Color.claude)
        glow.colors = [color.withAlphaComponent(0).cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
        glow.startPoint = CGPoint(x: 0, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(track)
        layer?.addSublayer(glow)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = bounds.height / 2
        track.frame = bounds
        glow.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.35, height: bounds.height)
        CATransaction.commit()
        animate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() }
    }

    private func animate() {
        guard bounds.width > 0 else { return }
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -bounds.width * 0.2
        sweep.toValue = bounds.width * 1.2
        sweep.duration = 1.6
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sweep.repeatCount = .infinity
        // Smooth enough for a soft glow, at a fraction of the display's rate.
        sweep.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
        sweep.isRemovedOnCompletion = false
        glow.add(sweep, forKey: "sweep")
    }
}
