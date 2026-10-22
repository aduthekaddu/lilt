import Foundation

/// Which outputs the menu can offer. Core Audio answers the facts; this only decides.
public enum OutputMenu {
    /// One device from Core Audio's list, reduced to the facts the menu decides on.
    public struct Candidate: Equatable, Sendable {
        public var id: UInt32
        /// Nil when Core Audio does not answer whether this device can be the default output.
        public var canBeDefault: Bool?
        public var hasOutputStreams: Bool

        public init(id: UInt32, canBeDefault: Bool?, hasOutputStreams: Bool) {
            self.id = id
            self.canBeDefault = canBeDefault
            self.hasOutputStreams = hasOutputStreams
        }
    }

    /// A device the menu shows. `checked` is the current default output.
    public struct Row: Equatable, Sendable {
        public var id: UInt32
        public var checked: Bool

        public init(id: UInt32, checked: Bool) {
            self.id = id
            self.checked = checked
        }
    }

    /// Devices the user can make the default output, in the order given.
    ///
    /// A device with no output streams is left out. A device that reports it cannot be the
    /// default output is left out, even when it is the current one. A device whose flag cannot
    /// be read stays. The current device, when it remains, is the checked row.
    public static func choosable(_ devices: [Candidate], current: UInt32?) -> [Row] {
        devices.compactMap { device in
            guard device.hasOutputStreams, device.canBeDefault != false else { return nil }
            return Row(id: device.id, checked: device.id == current)
        }
    }
}
