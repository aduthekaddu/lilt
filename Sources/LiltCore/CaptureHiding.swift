import Foundation

public enum CaptureHiding: String, Sendable, CaseIterable {
    case nothing, privateParts, everything

    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .nothing
    }

    public init?(argument: String) {
        switch argument {
        case "on": self = .everything
        case "private": self = .privateParts
        case "off": self = .nothing
        default: return nil
        }
    }

    public static let usage = "capture-hide takes on, private, or off"

    public func hides(isPrivate: @autoclosure () -> Bool) -> Bool {
        switch self {
        case .nothing: false
        case .privateParts: isPrivate()
        case .everything: true
        }
    }
}

extension Activity {
    /// Lilt's own notices, which belong to no part.
    public static let noticeSource = "notice", fullShelfSource = "shelf.full"

    public var isPrivate: Bool {
        switch content {
        // Lilt does not know what a Liltlet shows.
        case .agents, .clipboard, .shelf, .files, .liltlet: true
        case .nowPlaying, .timer, .battery, .vitals: false
        case .generic:
            switch part {
            case .calendar, .scripts, .agents, .clipboard, .liltlets: true
            case .nowPlaying, .timers, .battery, .shelf, .vitals, .heat, .drives, .audioOutput, .stayAwake, .volume, .brightness: false
            case nil:
                // The quick line's receipt can repeat a note, and a command shows its output. What is of no known part is private.
                ![WelcomeStep.source, Self.noticeSource, Self.fullShelfSource].contains(source)
            }
        }
    }
}

extension Activity {
    /// Of files and clips the closed island shows a symbol and how many there are. Else one file on the shelf would
    /// take the music out of every picture too.
    var isPrivateWhenClosed: Bool {
        switch content {
        case .shelf, .clipboard: false
        case .nowPlaying, .timer, .battery, .generic, .agents, .files, .vitals, .liltlet: isPrivate
        }
    }
}

extension IslandModel {
    public func showsPrivateContent(at now: Date) -> Bool {
        switch presentation {
        case .hidden, .dormant, .hud: false
        case .compact(let first, let second, let third):
            [first, second, third].contains { $0?.isPrivateWhenClosed == true }
        case .peek(let first, let second, let third):
            // A peek names the last file or clip. The bubbles beside it do not.
            first.isPrivate || [second, third].contains { $0?.isPrivateWhenClosed == true }
        case .expanded(let page, let first, let second):
            (hud == nil && headerAlert?.isPrivate == true)
                || isPrivate(page, first, second, at: now)
                || pageSlide?.beside.contains { isPrivate($0.page, $0.activity, $0.secondary, at: now) } == true
        }
    }

    private func isPrivate(_ page: ExpandedPage, _ first: Activity?, _ second: Activity?, at now: Date) -> Bool {
        switch page {
        case .line, .dropZone: return true
        case .activity, .duo: return first?.isPrivate == true || second?.isPrivate == true
        case .home:
            // Home goes by the minute. It can start to name an event without another calendar read, so a later day's counts too.
            let minute = Calendar.current.dateInterval(of: .minute, for: now)?.start ?? now
            return agenda.contains { event in
                guard let start = event.start, !event.isAllDay, !event.isDeclined else { return false }
                return start > minute
            }
        }
    }
}

/// Only the fade that started this rise may let the window back into pictures.
public struct CaptureCurtain: Sendable {
    private enum Position: Equatable, Sendable {
        case up, down, rising(UInt64)
    }

    private var position = Position.up
    private var serial: UInt64 = 0

    public init() {}

    public var isHidden: Bool { position != .up }
    public var isRising: Bool { if case .rising = position { true } else { false } }

    /// Returns a ticket only when a new wait starts.
    public mutating func update(_ mode: CaptureHiding, isPrivate: @autoclosure () -> Bool) -> UInt64? {
        if mode.hides(isPrivate: isPrivate()) {
            position = .down
        } else if mode == .nothing {
            position = .up
        } else if position == .down {
            serial &+= 1
            position = .rising(serial)
            return serial
        }
        return nil
    }

    public mutating func settled(_ ticket: UInt64) {
        if position == .rising(ticket) { position = .up }
    }
}
