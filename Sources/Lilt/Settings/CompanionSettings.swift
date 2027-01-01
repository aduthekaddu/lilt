import LiltCore
import SwiftUI

struct CompanionSettings: View {
    @Bindable var preferences: Preferences
    let isOnScreen: Bool
    @LocalState private var previewModel = CompanionModel()
    @LocalState private var demoMood: CompanionMood? = nil

    private var activeSkin: CompanionSkin {
        CompanionSkin(rawValue: preferences.companionSkin) ?? .obsidian
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show Pip in the island", isOn: $preferences.showCompanion).item(.showCompanion)
                Toggle("Follow the pointer with its eyes", isOn: $preferences.companionTracksPointer).item(.companionTracksPointer)
                    .disabled(!preferences.showCompanion)
            } footer: {
                Text("Pip reacts to your music, your files and your coding agents. Its eyes move only while the pointer is on the island, so it costs nothing at rest.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Skin") {
                HStack(spacing: 12) {
                    ForEach(CompanionSkin.allCases) { skin in
                        SkinSwatch(skin: skin, selected: activeSkin == skin) {
                            preferences.companionSkin = skin.rawValue
                            previewModel.skin = skin
                        }
                    }
                }
                .padding(.vertical, 4)
                .item(.companionSkin)
            }

            Section {
                VStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black)
                        Button {
                            demoMood = nil
                            previewModel.poke()
                        } label: {
                            PipView(mood: demoMood ?? previewModel.mood, tint: activeSkin.primaryColor, gaze: previewModel.gaze, size: 84, blinks: isOnScreen)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(height: 118)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            guard preferences.companionTracksPointer else { return }
                            previewModel.setGaze(CompanionGaze.looking(dx: point.x - 190, dy: point.y - 59, radius: 110))
                        case .ended:
                            previewModel.pointerLeft()
                        }
                    }

                    HStack(spacing: 6) {
                        ForEach([CompanionMood.calm, .working, .dancing, .waiting, .celebrating, .dizzy], id: \.self) { mood in
                            Button(mood.rawValue.capitalized) {
                                demoMood = mood == .calm ? nil : mood
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Playground")
            } footer: {
                Text("Move the pointer across the preview to watch Pip look around, or click Pip to poke it.")
                    .foregroundStyle(.secondary)
            }
        }
        .environment(\.islandMotion, preferences.motion)
        .onAppear {
            previewModel.skin = activeSkin
            previewModel.tracksPointer = preferences.companionTracksPointer
            previewModel.hapticsEnabled = preferences.haptics
            previewModel.onSound = { SoundEngine.shared.play($0) }
        }
        .onChange(of: preferences.companionSkin) { _, _ in previewModel.skin = activeSkin }
        .onChange(of: preferences.companionTracksPointer) { _, on in previewModel.tracksPointer = on }
    }
}

struct SkinSwatch: View {
    let skin: CompanionSkin
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 4) {
                PipView(mood: .calm, tint: skin.primaryColor, size: 34)
                    .padding(7)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.accentColor, lineWidth: 2)
                                .padding(-3)
                        }
                    }
                    .contentShape(Rectangle())
                Text(skin.title)
                    .font(.system(size: 10, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(skin.title) skin"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
