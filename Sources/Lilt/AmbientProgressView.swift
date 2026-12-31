import LiltCore
import SwiftUI

/// Minimal progress hairline tracing the lower rim of the closed island.
/// Runs a 1 Hz timeline only while time-driven progress is advancing on normal power,
/// staying at 0 Hz when paused, static, or in Low Power Mode.
struct AmbientProgressView: View {
    let progress: AmbientProgress
    let geometry: IslandGeometry
    let lowPowerMode: Bool
    let accent: Color?
    let artworkTint: Color?
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let color = resolvedColor
        Group {
            if progress.ticks && !lowPowerMode {
                TimelineView(.periodic(from: progress.beat ?? .now, by: 1)) { context in
                    stroke(fraction: progress.fraction(at: context.date), color: color)
                }
            } else {
                stroke(fraction: progress.fraction(at: .now), color: color)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func stroke(fraction: Double, color: Color) -> some View {
        let clamped = min(1, max(0, fraction))
        let edge = IslandBottomEdge(geometry, inset: 1.0)
        return ZStack {
            edge.stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            if clamped > 0.001 {
                if !lowPowerMode {
                    edge.trim(from: 0, to: clamped)
                        .stroke(color.opacity(0.32), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .blur(radius: 1.5)
                }
                edge.trim(from: 0, to: clamped)
                    .stroke(color.opacity(0.92), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
        .animation(progressAnimation, value: progress.kind)
    }

    private var progressAnimation: Animation? {
        guard case .determinate = progress.kind, let spring = (motion ?? MotionSystem()).progressSpring else { return nil }
        return .spring(response: spring.response, dampingFraction: spring.dampingRatio)
    }

    private var resolvedColor: Color {
        if let accent { return accent }
        switch progress.kind {
        case .nowPlaying:
            return artworkTint ?? LiltStyle.defaultAccent
        case .timer:
            return LiltStyle.timer
        case .determinate(_, let color):
            return color.map { LiltStyle.accent($0) } ?? LiltStyle.defaultAccent
        }
    }
}
