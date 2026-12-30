import LiltCore
import SwiftUI

struct MotionSettings: View {
    @Bindable var preferences: Preferences
    /// The preview plays only while someone can see it.
    let isOnScreen: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var motion: MotionSystem { preferences.motion }

    var body: some View {
        Form {
            Section {
                Picker("Character", selection: $preferences.motionPresetName) {
                    ForEach(MotionPreset.all, id: \.name) { preset in Text(preset.name).tag(preset.name) }
                }
                .pickerStyle(.segmented)
                Toggle("Reduce motion", isOn: $preferences.reduceMotion)
            } footer: {
                Text("Gentle settles softly, Snappy responds fast, Playful adds expressive bounce. Closing never bounces.")
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack(alignment: .center, spacing: 18) {
                    MotionPreview(playing: isOnScreen && !motion.reduceMotion && !systemReduceMotion ? motion : nil,
                                  motion: motion)
                        .frame(width: 230, height: 118)
                    VStack(alignment: .leading, spacing: 8) {
                        SpringReadout(name: "Open", spring: motion.spring(.open))
                        SpringReadout(name: "Close", spring: motion.spring(.close))
                        SpringReadout(name: "HUD", spring: motion.spring(.hud))
                        SpringReadout(name: "Micro", spring: motion.spring(.micro))
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Preview")
            } footer: {
                Text("Click the preview to toggle and interrupt the spring mid-flight.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A miniature island that opens and closes with the springs it plays. With none it rests open.
/// Clicking it triggers an immediate transition so you can test interruptibility by hand.
private struct MotionPreview: View {
    let playing: MotionSystem?
    let motion: MotionSystem
    @LocalState private var open = true
    @Environment(\.renderMeter) private var meter

    var body: some View {
        let notch = NotchMetrics(width: 64, height: 12, hasNotch: true)
        let geometry = open
            ? IslandGeometry(width: 190, height: 82, topRadius: 5, bottomRadius: 18)
            : IslandGeometry(width: 104, height: 12, topRadius: 3, bottomRadius: 6)
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.32, green: 0.36, blue: 0.62), Color(red: 0.62, green: 0.4, blue: 0.5)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            IslandShape(geometry).fill(Color.black)
            Rectangle().fill(Color.black).frame(width: notch.width, height: notch.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            let spring = motion.spring(open ? .close : .open)
            withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) { open.toggle() }
            meter?.previewTurn()
        }
        .task(id: playing) {
            guard let playing else {
                open = true
                return
            }
            while true {
                // Changing the springs, leaving the page and hiding the window cancel the sleep.
                do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                let spring = playing.spring(open ? .close : .open)
                withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) { open.toggle() }
                meter?.previewTurn()
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Preview of the island opening and closing"))
        .accessibilityAddTraits(.isImage)
    }
}

private struct SpringReadout: View {
    let name: String
    let spring: SpringSpec

    var body: some View {
        HStack(spacing: 10) {
            SpringCurve(spring: spring).frame(width: 54, height: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12, weight: .semibold))
                Text(String(format: "%.0f%% bounce · settles in %.2f s", spring.overshoot * 100, spring.settlingTime()))
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The spring's step response over its first 0.8 s.
private struct SpringCurve: View {
    let spring: SpringSpec

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let samples = 60
            for i in 0...samples {
                let t = Double(i) / Double(samples) * 0.8
                let y = spring.value(at: t)
                let point = CGPoint(x: size.width * CGFloat(i) / CGFloat(samples), y: size.height * (1 - CGFloat(y) / 1.15))
                i == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            let target = size.height * (1 - 1 / 1.15)
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: target)); $0.addLine(to: CGPoint(x: size.width, y: target)) },
                           with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
            context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
        }
    }
}
