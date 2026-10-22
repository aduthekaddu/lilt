import Foundation

/// How an audio device connects, from Core Audio's transport type (a four-character code).
public enum AudioTransport: Equatable, Sendable {
    case builtIn, usb, bluetooth, hdmi, displayPort, airPlay, thunderbolt, virtual, aggregate, other

    public init(code: UInt32) {
        switch code {
        case Self.fourCC("bltn"): self = .builtIn
        case Self.fourCC("usb "): self = .usb
        case Self.fourCC("blue"), Self.fourCC("blea"): self = .bluetooth
        case Self.fourCC("hdmi"): self = .hdmi
        case Self.fourCC("dprt"): self = .displayPort
        case Self.fourCC("airp"): self = .airPlay
        case Self.fourCC("thun"): self = .thunderbolt
        case Self.fourCC("virt"): self = .virtual
        case Self.fourCC("grup"), Self.fourCC("agrp"): self = .aggregate
        default: self = .other
        }
    }

    static func fourCC(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// The default output as Lilt compares it: the name Core Audio reports, and how the device connects.
/// Two readings with the same name and transport are the same route, even when the device id changed.
public struct AudioRoute: Equatable, Sendable {
    public var name: String
    public var transport: AudioTransport

    public init(name: String, transport: AudioTransport) {
        self.name = name
        self.transport = transport
    }
}

/// What to show when the default output route changes.
public enum AudioOutputChange {
    public static let activityID: ActivityID = "audio.output"

    /// The peek for a change from `previous` to `current`, if this change should show.
    ///
    /// Nothing is shown for the route already in use when listening starts (`previous` is nil),
    /// for a repeat of the same route, or for a choice made in Lilt's own output menu
    /// (`fromPicker`), which is already on screen. Every other change is shown, including a
    /// virtual device and the return to the built-in speakers. A jack that keeps one device and
    /// only changes its name, from speakers to headphones, is a new route.
    public static func decision(previous: AudioRoute?, current: AudioRoute, fromPicker: Bool) -> GenericContent? {
        guard let previous, !fromPicker, previous != current, !current.name.isEmpty else { return nil }
        return content(deviceName: current.name, transport: current.transport)
    }

    /// A symbol for the device: AirPods by model, headphones, a display, AirPlay, or a speaker.
    public static func symbol(transport: AudioTransport, name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods") {
            if lower.contains("max") { return "airpodsmax" }
            if lower.contains("pro") { return "airpodspro" }
            return "airpods"
        }
        if lower.contains("beats") { return "beats.headphones" }
        if ["headphone", "headset", "earbud", "earphone", "buds"].contains(where: lower.contains) { return "headphones" }
        switch transport {
        case .bluetooth: return "headphones"
        case .hdmi, .displayPort: return "display"
        case .thunderbolt: return lower.contains("display") ? "display" : "hifispeaker.fill"
        case .airPlay: return lower.contains("tv") ? "appletv.fill" : "airplayaudio"
        case .builtIn: return "speaker.wave.2.fill"
        default: return "hifispeaker.fill"
        }
    }

    public static func content(deviceName: String, transport: AudioTransport) -> GenericContent {
        GenericContent(title: "Playing through \(deviceName)", symbol: symbol(transport: transport, name: deviceName))
    }
}
