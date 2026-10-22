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

/// The default output as Lilt compares it: the device id, the name Core Audio reports, and how it connects.
/// The id is part of the route, so two devices that share a name and a transport are still a change.
/// A jack that keeps one device id and only renames it, from speakers to headphones, is a change too.
public struct AudioRoute: Equatable, Sendable {
    public var id: UInt32
    public var name: String
    public var transport: AudioTransport

    public init(id: UInt32, name: String, transport: AudioTransport) {
        self.id = id
        self.name = name
        self.transport = transport
    }
}

/// What to show when the default output route changes.
public enum AudioOutputChange {
    public static let activityID: ActivityID = "audio.output"

    /// Why a reading does not peek.
    public enum Skip: String, Equatable, Sendable {
        case launch, sameRoute, fromPicker, emptyName
    }

    /// A peek, or the reason to stay quiet.
    public enum Decision: Equatable, Sendable {
        case peek(GenericContent)
        case skip(Skip)

        public var peek: GenericContent? {
            if case .peek(let content) = self { return content }
            return nil
        }

        public var skip: Skip? {
            if case .skip(let reason) = self { return reason }
            return nil
        }
    }

    /// The peek for a change from `previous` to `current`, or why there is none.
    ///
    /// Nothing is shown for the route already in use when listening starts (`previous` is nil),
    /// for a repeat of the same route, for an empty name, or for a choice made in Lilt's own
    /// output menu (`fromPicker`), which is already on screen. Every other change is shown,
    /// including a virtual device, the return to the built-in speakers, and a second device
    /// that happens to have the same name and transport.
    public static func decision(previous: AudioRoute?, current: AudioRoute, fromPicker: Bool) -> Decision {
        guard let previous else { return .skip(.launch) }
        if fromPicker { return .skip(.fromPicker) }
        if current.name.isEmpty { return .skip(.emptyName) }
        if previous == current { return .skip(.sameRoute) }
        return .peek(content(deviceName: current.name, transport: current.transport))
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

/// Remembers a device the output menu just wrote, so the notification from that write does not peek.
/// The hold lasts until that device is observed, the write fails, or `timeout` elapses.
/// A different device observed while the hold is open is not treated as the menu's choice.
public struct OutputChoiceHold: Sendable {
    public static let timeout: TimeInterval = 2

    public private(set) var deviceID: UInt32?
    public private(set) var deadline: Date?
    private var serial = 0

    public init() {}

    public var isHolding: Bool { deviceID != nil }

    /// Begin waiting. Returns the serial an expiry callback must pass back.
    @discardableResult
    public mutating func arm(deviceID: UInt32, now: Date) -> Int {
        serial += 1
        self.deviceID = deviceID
        deadline = now.addingTimeInterval(Self.timeout)
        return serial
    }

    public mutating func fail() {
        deviceID = nil
        deadline = nil
    }

    /// True when `id` is the device this hold is waiting for and the deadline has not passed.
    /// A match clears the hold. Any other id leaves it in place. At the deadline the hold clears
    /// and the reading is not suppressed, so a later switch to the same device can peek.
    public mutating func suppresses(_ id: UInt32, now: Date) -> Bool {
        guard deviceID != nil else { return false }
        if let deadline, now >= deadline {
            fail()
            return false
        }
        guard id == deviceID else { return false }
        fail()
        return true
    }

    /// Drops the hold if this is still the arm from `serial` and the deadline has passed.
    /// An expiry from an older arm does nothing.
    public mutating func expire(serial armed: Int, now: Date) {
        guard serial == armed, deviceID != nil else { return }
        if let deadline, now >= deadline { fail() }
    }
}
