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

/// The peek shown when the default output device changes.
public enum AudioOutputChange {
    public static let activityID: ActivityID = "audio.output"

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
