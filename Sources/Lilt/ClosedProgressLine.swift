import LiltCore
import SwiftUI

/// How far a song or a timer has come, along the lower edge of the closed island. It is drawn once a second or
/// less (`ProgressLine.nextDrawing`), and once and for all while nothing moves or when it has arrived.
struct ClosedProgressLine: View {
    let line: ProgressLine
    let geometry: IslandGeometry
    let tint: Color
    @Environment(\.islandMotion) private var motion
    @Environment(\.displayScale) private var displayScale
    @LocalState private var isLit = false

    private static let style = StrokeStyle(lineWidth: 1.5, lineCap: .round)

    var body: some View {
        let edge = IslandLowerEdge(geometry, inset: 2)
        ZStack {
            edge.stroke(Color.white.opacity(0.13), style: Self.style)
            TimelineView(ProgressDrawings(line: line, width: geometry.width, pixel: 1 / displayScale)) { done(of: edge, at: $0.date) }
        }
        // A tick moves it by a pixel, at once. Only news, such as a seek or a pause, slides it.
        .animation((motion ?? MotionSystem()).progressSpring.map { .spring(response: $0.response, dampingFraction: $0.dampingRatio) }, value: line)
        // It lights up once the island is closed: on the way there it would be off the edge, since it lacks the speed
        // that fingers gave the outline.
        .opacity(isLit ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: 0.25).delay(0.2)) { isLit = true } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func done(of edge: IslandLowerEdge, at date: Date) -> some View {
        edge.trim(from: 0, to: line.share(at: date)).stroke(tint, style: Self.style)
    }
}

/// The moments at which the line has moved by a pixel, until it has arrived.
struct ProgressDrawings: TimelineSchedule {
    let line: ProgressLine
    let width: Double
    let pixel: Double

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        sequence(first: start) { line.nextDrawing(after: $0, width: width, pixel: pixel) }.thenNever
    }
}

extension Sequence where Element == Date {
    /// These moments, and then one that never comes. Once the last moment of a `TimelineView` is over while it is on
    /// screen, it lays out at the display's rate, so every schedule that comes to an end goes through this.
    var thenNever: AnySequence<Date> {
        AnySequence {
            var moments = makeIterator(), isOver = false
            return AnyIterator {
                if let moment = moments.next() { return moment }
                defer { isOver = true }
                return isOver ? nil : .distantFuture
            }
        }
    }
}

/// The island's outline from its left side round both lower corners to its right side, a little inside.
struct IslandLowerEdge: Shape {
    private var outline: IslandShape
    private let inset: Double

    init(_ geometry: IslandGeometry, inset: Double) {
        outline = IslandShape(geometry)
        self.inset = inset
    }

    var animatableData: IslandShape.AnimatableData {
        get { outline.animatableData }
        set { outline.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path { outline.lowerEdge(in: rect, inset: inset) }
}
