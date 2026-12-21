import AppKit
import SwiftUI

/// Decides whether a two-finger trackpad scroll is a sideways swipe. Kept apart from NSEvent so it can be tested.
/// One gesture skips at most once, and a scroll that starts out vertical never counts.
struct SwipeRecognizer {
    enum Direction { case next, previous }

    /// Movement before the gesture picks an axis, so a slight wobble at the start doesn't decide it.
    static let lockDistance: CGFloat = 10
    /// Sideways travel, in points, that makes a skip.
    static let threshold: CGFloat = 60

    private enum Axis { case horizontal, vertical }
    private var x: CGFloat = 0, y: CGFloat = 0
    private var axis: Axis?
    private(set) var isTracking = false
    private(set) var hasFired = false

    /// How far the fingers have gone sideways while the gesture counts as horizontal, else 0.
    var horizontalTravel: CGFloat { axis == .horizontal && !hasFired ? x : 0 }

    mutating func begin() {
        x = 0; y = 0; axis = nil; hasFired = false; isTracking = true
    }

    /// `dx` is the fingers' own movement, positive to the right, whatever the scroll direction setting.
    mutating func move(dx: CGFloat, dy: CGFloat) -> Direction? {
        guard isTracking, !hasFired else { return nil }
        x += dx
        y += dy
        if axis == nil, abs(x) + abs(y) >= Self.lockDistance {
            // Clearly sideways, or it is a scroll and stays one.
            axis = abs(x) > abs(y) * 2 ? .horizontal : .vertical
        }
        guard axis == .horizontal, abs(x) >= Self.threshold else { return nil }
        hasFired = true
        // Like flicking a card away: fingers to the left bring the next track.
        return x < 0 ? .next : .previous
    }

    mutating func end() { isTracking = false }
}

/// Two-finger swipes over the open music row skip tracks. IslandController hands over the scroll events
/// the island receives (only while the pointer is over it); the artwork follows the fingers a little.
final class SwipeToSkip: ObservableObject {
    /// Sideways shift of the artwork, in points.
    @Published private(set) var nudge: CGFloat = 0
    var onSkip: ((SwipeRecognizer.Direction) -> Void)?

    private var recognizer = SwipeRecognizer()

    /// `startsInRow` only matters for the first event of a gesture.
    func handle(_ event: NSEvent, startsInRow: Bool) {
        // Mouse wheels have no phases, and momentum comes after the fingers lift: neither may skip.
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.began) {
            // A new gesture elsewhere also ends any earlier one whose end never came.
            guard startsInRow, Preferences.shared.swipeToSkip else { return cancel() }
            recognizer.begin()
        }
        guard recognizer.isTracking else { return }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            recognizer.end()
            settle()
            return
        }
        guard event.phase.contains(.changed) || event.phase.contains(.began) else { return }
        // With natural scrolling the deltas already follow the fingers; without it they are reversed.
        let flip: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        if let direction = recognizer.move(dx: event.scrollingDeltaX * flip, dy: event.scrollingDeltaY * flip) {
            skip(direction)
        } else if recognizer.horizontalTravel != 0 {
            // Rubber-banded, so the artwork leans toward the swipe without leaving its place.
            let travel = recognizer.horizontalTravel
            nudge = 12 * travel / (abs(travel) + 40)
        }
    }

    /// Forgets the gesture under way, for when its end can no longer arrive (the island closed).
    func cancel() {
        recognizer.end()
        settle()
    }

    private func skip(_ direction: SwipeRecognizer.Direction) {
        onSkip?(direction)
        withAnimation(.easeOut(duration: 0.1)) { nudge = direction == .next ? -16 : 16 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.settle() }
    }

    private func settle() {
        guard nudge != 0 else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { nudge = 0 }
    }
}

/// Moves the artwork with the swipe. Its own view, so only it redraws while the fingers move.
struct SwipeNudge: ViewModifier {
    @ObservedObject var swipe: SwipeToSkip

    func body(content: Content) -> some View { content.offset(x: swipe.nudge) }
}
