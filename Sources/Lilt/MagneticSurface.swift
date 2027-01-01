import LiltCore
import SwiftUI

/// Subtle pointer-tracking 3D tilt, magnetic pull, and cursor-following specular spotlight for
/// interactive cards, artwork, and tiles. Zero idle cost: evaluated only via `onContinuousHover`
/// while the pointer moves over the view inside an open surface, and flat under Reduce Motion.
struct MagneticSurfaceModifier: ViewModifier {
    let field: MagneticField
    let cornerRadius: CGFloat
    let spotlightOpacity: Double
    @Environment(\.islandMotion) private var motion
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @LocalState private var response = MagneticResponse.rest
    @LocalState private var size = CGSize.zero

    private var reduceMotion: Bool { motion?.reduceMotion == true || systemReduceMotion }

    func body(content: Content) -> some View {
        let micro = (motion ?? MotionSystem()).spring(.micro)
        let active = !reduceMotion && response.intensity > 0
        content
            .overlay {
                if spotlightOpacity > 0, active {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(spotlightOpacity * response.intensity),
                                    Color.white.opacity(0),
                                ],
                                center: UnitPoint(x: response.spotX, y: response.spotY),
                                startRadius: 2,
                                endRadius: max(size.width, size.height) * 0.78
                            )
                        )
                        .allowsHitTesting(false)
                }
            }
            .rotation3DEffect(
                .degrees(active ? response.pitchDegrees : 0),
                axis: (x: 1, y: 0, z: 0),
                perspective: 0.45
            )
            .rotation3DEffect(
                .degrees(active ? response.yawDegrees : 0),
                axis: (x: 0, y: 1, z: 0),
                perspective: 0.45
            )
            .offset(x: active ? response.offsetX : 0, y: active ? response.offsetY : 0)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { size = proxy.size }
                        .onChange(of: proxy.size) { _, new in size = new }
                }
            }
            .onContinuousHover { phase in
                guard !reduceMotion else {
                    if response != .rest { response = .rest }
                    return
                }
                switch phase {
                case .active(let point):
                    response = field.response(
                        x: Double(point.x),
                        y: Double(point.y),
                        width: Double(size.width),
                        height: Double(size.height),
                        reduceMotion: false
                    )
                case .ended:
                    response = .rest
                }
            }
            .animation(reduceMotion ? nil : .spring(response: micro.response, dampingFraction: micro.dampingRatio), value: response)
    }
}

extension View {
    func magneticSurface(maxTilt: Double = 6.5, maxShift: Double = 3.0, strength: Double = 1.0,
                         cornerRadius: CGFloat = 12, spotlightOpacity: Double = 0.14) -> some View {
        modifier(MagneticSurfaceModifier(
            field: MagneticField(maxTiltDegrees: maxTilt, maxShift: maxShift, strength: strength),
            cornerRadius: cornerRadius,
            spotlightOpacity: spotlightOpacity
        ))
    }
}
