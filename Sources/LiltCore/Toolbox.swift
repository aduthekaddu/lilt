import Foundation

/// A part of Lilt that the user can turn off. Whatever puts a page, a pop-up or a HUD on the island belongs to
/// one of them, and this is the only list there is.
///
/// To add a part, add a case and its facts here, what runs for it in `AppDelegate.sources(of:)`, and its colour
/// in `ToolboxSettings`. The compiler asks for all three, and the switch, the page's place and "off means off"
/// come with it (docs/architecture.md, "The toolbox").
public enum LiltPart: String, CaseIterable, Sendable {
    // Those with a page of their own come first, in the order Settings lists them until the user moves one.
    case nowPlaying, timers, agents, calendar, scripts, stayAwake, shelf, clipboard, mirror, vitals
    case battery, heat, drives, audioOutput, volume, brightness

    private struct Facts {
        var title: String
        /// What it is for, in one line.
        var detail: String
        var symbol: String
        /// The `source` its activities carry, without what follows a colon. Empty when it shows only HUDs.
        var sources: [String]
        /// Where its switch is stored. The older parts keep the key they had before there was a toolbox.
        var key: String
        /// Whether its page has a place of its own in the order. What only pops up for a moment has none.
        var hasPage = true
        var isOnAtFirst = true
    }

    private var facts: Facts {
        switch self {
        case .nowPlaying:
            Facts(title: "Now Playing", detail: "Music and videos, with their controls", symbol: "music.note",
                  sources: ["nowplaying"], key: "part.nowPlaying")
        case .timers:
            Facts(title: "Timers", detail: "Timers and focus sessions", symbol: "timer",
                  sources: ["timer"], key: "part.timers")
        case .agents:
            Facts(title: "Coding agents", detail: "What they do, and what they ask", symbol: "terminal.fill",
                  sources: [AgentLedger.source], key: "agentHooksEnabled")
        case .calendar:
            Facts(title: "Upcoming events", detail: "Ten minutes before they start, with a Join button", symbol: "calendar",
                  sources: ["calendar"], key: "upcomingEvents", isOnAtFirst: false)
        case .scripts:
            Facts(title: "Scripts", detail: "Activities and questions from the lilt command", symbol: "applescript.fill",
                  sources: ["external", QuestionRequest.source], key: "part.scripts")
        case .stayAwake:
            Facts(title: "Stay Awake", detail: "Keeps the display on for a while", symbol: "cup.and.saucer.fill",
                  sources: [KeepAwakeLedger.source], key: "part.stayAwake")
        case .shelf:
            Facts(title: "Shelf", detail: "Files you drop here, and the tray a shake opens", symbol: "tray.full.fill",
                  sources: ["shelf", "transform"], key: "part.shelf")
        case .clipboard:
            Facts(title: "Clipboard and notes", detail: "What you copied, and a page to write on", symbol: "doc.on.clipboard.fill",
                  sources: ["clipboard"], key: "clipboardHistory")
        case .mirror:
            Facts(title: "Mirror", detail: "How you look on camera, before a call", symbol: "person.crop.square",
                  sources: ["mirror"], key: "mirror", isOnAtFirst: false)
        case .vitals:
            Facts(title: "Vitals", detail: "How busy the Mac is, measured while you look", symbol: "waveform.path.ecg",
                  sources: ["vitals"], key: "vitals")
        case .battery:
            Facts(title: "Battery", detail: "Plugged in, low and full", symbol: "battery.75percent",
                  sources: ["battery"], key: "batteryMoments", hasPage: false)
        case .heat:
            Facts(title: "Heat", detail: "When the Mac gets so hot that macOS slows it down", symbol: "thermometer.high",
                  sources: ["heat"], key: "heatWarning", hasPage: false)
        case .drives:
            Facts(title: "Drives", detail: "Disks you connect, with an Eject button", symbol: "externaldrive.fill",
                  sources: ["drives"], key: "drives", hasPage: false)
        case .audioOutput:
            Facts(title: "Audio output", detail: "When the sound goes to another device", symbol: "hifispeaker.fill",
                  sources: ["audio"], key: "audioOutputChanges", hasPage: false)
        case .volume:
            Facts(title: "Volume", detail: "How loud it is, as you change it", symbol: "speaker.wave.2.fill",
                  sources: [], key: "volumeHUD", hasPage: false)
        case .brightness:
            Facts(title: "Brightness", detail: "How bright the display is, as you change it", symbol: "sun.max.fill",
                  sources: [], key: "brightnessHUD", hasPage: false)
        }
    }

    public var title: String { facts.title }
    public var detail: String { facts.detail }
    public var symbol: String { facts.symbol }
    public var key: String { facts.key }
    public var sources: [String] { facts.sources }
    public var hasPage: Bool { facts.hasPage }
    public var isOnAtFirst: Bool { facts.isOnAtFirst }

    private static let bySource = Dictionary(uniqueKeysWithValues: allCases.flatMap { part in part.facts.sources.map { ($0, part) } })

    /// The part whose activities carry `source`. Nil for what belongs to no part, such as the welcome.
    public init?(source: String) {
        guard let part = Self.bySource[String(source.prefix { $0 != ":" })] else { return nil }
        self = part
    }
}

extension Activity {
    public var part: LiltPart? { LiltPart(source: source) }
}

/// A page that has a place of its own in the user's order. A part can have several open at once, such as one for each
/// timer. They stay together.
public enum PageKind: Hashable, Sendable {
    case home
    case part(LiltPart)

    /// Every page there can be, in the order Settings lists them until the user moves one.
    public static let all: [PageKind] = LiltPart.allCases.filter(\.hasPage).map(PageKind.part) + [.home]

    public var title: String {
        switch self {
        case .home: "Home"
        case .part(let part): part.title
        }
    }

    public var detail: String {
        switch self {
        case .home: "The greeting, and the tools you choose below"
        case .part(let part): part.detail
        }
    }

    public var symbol: String {
        switch self {
        case .home: "house.fill"
        case .part(let part): part.symbol
        }
    }

    var stored: String {
        switch self {
        case .home: "home"
        case .part(let part): part.rawValue
        }
    }

    /// Nil for a page this version does not know.
    init?(stored: String) {
        guard let kind = Self.all.first(where: { $0.stored == stored }) else { return nil }
        self = kind
    }
}

/// A button of Home's row.
///
/// To add one, add a case here and what it draws in `HomeToolButton`.
public enum HomeTool: String, CaseIterable, Sendable {
    case focus, stayAwake, timers, clipboard, notes, mirror, settings

    /// Home's row until the user changes it.
    public static let atFirst: [HomeTool] = [.focus, .stayAwake, .timers]

    /// It leaves Home while this part is off.
    public var part: LiltPart? {
        switch self {
        case .focus, .timers: .timers
        case .stayAwake: .stayAwake
        case .clipboard, .notes: .clipboard
        case .mirror: .mirror
        case .settings: nil
        }
    }

    public var title: String {
        switch self {
        case .focus: "Focus"
        case .stayAwake: "Stay Awake"
        case .timers: "Timers"
        case .clipboard: "Clipboard"
        case .notes: "Notes"
        case .mirror: "Mirror"
        case .settings: "Settings"
        }
    }

    public var detail: String {
        switch self {
        case .focus: "25 minutes, then a break"
        case .stayAwake: "Keeps the display on for an hour"
        case .timers: "5, 10 and 25 minutes, or a length you type"
        case .clipboard: "Goes to what you copied"
        case .notes: "Goes to your notes"
        case .mirror: "Turns on the camera, and shows you to yourself"
        case .settings: "Opens this window"
        }
    }

    public var symbol: String {
        switch self {
        case .focus: "flame.fill"
        case .stayAwake: "cup.and.saucer.fill"
        case .timers: "timer"
        case .clipboard: "doc.on.clipboard.fill"
        case .notes: "note.text"
        case .mirror: "person.crop.square"
        case .settings: "gearshape.fill"
        }
    }
}

/// How the user arranged Lilt: which parts are off, the order of the pages, which of them have no button in the open
/// island's header, and the tools on Home. A new one is Lilt as it comes, with every part on.
///
/// `IslandModel` applies it. A part that is off can put nothing on the island, whatever its source still sends.
public struct Toolbox: Equatable, Sendable {
    public private(set) var off: Set<LiltPart>
    /// Empty until the user moves a page. Until then the pages go by what happens now, and Home is the last one.
    public private(set) var order: [PageKind]
    public private(set) var hidden: Set<PageKind>
    /// What the user chose for Home. `homeTools` are those it can show now.
    public private(set) var chosenTools: [HomeTool]

    public init(off: Set<LiltPart> = [], order: [PageKind] = [], hidden: Set<PageKind> = [], chosenTools: [HomeTool] = HomeTool.atFirst) {
        self.off = off
        self.order = order
        self.hidden = hidden
        self.chosenTools = chosenTools
    }

    // MARK: - What is stored

    public static let orderKey = "pageOrder", hiddenKey = "hiddenPages", toolsKey = "homeTools"

    /// Reads what `stored` wrote. Names this version does not know are left out, and so is a name that comes twice.
    public init(isOn: (LiltPart) -> Bool, order: [String], hidden: [String], tools: [String]?) {
        self.init(off: Set(LiltPart.allCases.filter { !isOn($0) }), order: Self.once(order.compactMap(PageKind.init)),
                  hidden: Set(hidden.compactMap(PageKind.init)),
                  chosenTools: tools.map { Self.once($0.compactMap(HomeTool.init)) } ?? HomeTool.atFirst)
    }

    public var storedOrder: [String] { order.map(\.stored) }
    public var storedHidden: [String] { hidden.map(\.stored).sorted() }
    public var storedTools: [String] { chosenTools.map(\.rawValue) }

    /// The same, with other lists than its own where they are given.
    public func with(order: [String]? = nil, hidden: [String]? = nil, tools: [String]? = nil) -> Toolbox {
        Toolbox(isOn: isOn, order: order ?? storedOrder, hidden: hidden ?? storedHidden, tools: tools ?? storedTools)
    }

    /// Every value to store, by its key.
    public var stored: [String: Any] {
        var values: [String: Any] = [Self.orderKey: storedOrder, Self.hiddenKey: storedHidden, Self.toolsKey: storedTools]
        for part in LiltPart.allCases { values[part.key] = isOn(part) }
        return values
    }

    /// The keys whose value differs from that of `other`, so that a change stores nothing the user did not touch.
    public func keysChanged(from other: Toolbox) -> [String] {
        var keys = LiltPart.allCases.filter { isOn($0) != other.isOn($0) }.map(\.key)
        if order != other.order { keys.append(Self.orderKey) }
        if hidden != other.hidden { keys.append(Self.hiddenKey) }
        if chosenTools != other.chosenTools { keys.append(Self.toolsKey) }
        return keys
    }

    // MARK: - Parts

    public func isOn(_ part: LiltPart) -> Bool { !off.contains(part) }

    public mutating func set(_ part: LiltPart, on: Bool) {
        if on { off.remove(part) } else { off.insert(part) }
    }

    /// Whether the island may show it.
    public func shows(_ activity: Activity) -> Bool { activity.part.map(isOn) ?? true }

    // MARK: - Pages

    /// Every page in its place, those of parts that are off included. A page that came with a newer version than the
    /// user's order goes behind the one it follows in `PageKind.all`.
    public var pageList: [PageKind] { order.isEmpty ? PageKind.all : Self.completed(order) }

    private static func once<Item: Hashable>(_ items: [Item]) -> [Item] {
        var seen = Set<Item>()
        return items.filter { seen.insert($0).inserted }
    }

    private static func completed(_ order: [PageKind]) -> [PageKind] {
        var list = order
        for (index, kind) in PageKind.all.enumerated() where !list.contains(kind) {
            // Those before it are in the list by now.
            let place = index == 0 ? 0 : (list.firstIndex(of: PageKind.all[index - 1]) ?? list.count - 1) + 1
            list.insert(kind, at: place)
        }
        return list
    }

    public mutating func move(_ page: PageKind, to index: Int) {
        var list = pageList
        guard let from = list.firstIndex(of: page), list.indices.contains(index), from != index else { return }
        list.insert(list.remove(at: from), at: index)
        order = list
    }

    /// Puts a page right behind another one, or first. `shown` are the pages in the header now, in its order, with
    /// one for each timer: without an order of the user's own the others go around them.
    public mutating func move(_ page: PageKind, behind other: PageKind?, shown: [PageKind]) {
        guard page != other else { return }
        var list = order.isEmpty ? Self.completed(Self.once(shown)) : pageList
        list.removeAll { $0 == page }
        list.insert(page, at: other.flatMap(list.firstIndex).map { $0 + 1 } ?? 0)
        // One of several timers past another: the header stays as it is, so nothing is fixed in its place either.
        guard list.flatMap({ kind in shown.filter { $0 == kind } }) != shown else { return }
        order = list
    }

    /// Every page stays where the list has it now.
    public mutating func keepOrder() { order = pageList }

    /// Back to the order of what happens now.
    public mutating func forgetOrder() { order = [] }

    public mutating func setHidden(_ page: PageKind, _ isHidden: Bool) {
        if isHidden { hidden.insert(page) } else { hidden.remove(page) }
    }

    /// Whether its page has no button in the header. It still opens from its pop-up, its bubble or its command.
    public func hidesPage(of activity: Activity) -> Bool { activity.part.map { hidden.contains(.part($0)) } ?? false }

    /// The open island's pages for these activities, which come highest-ranked first. There is always one.
    public func pages(of ranked: [Activity]) -> [ExpandedPage] {
        let shown = ranked.filter { !hidesPage(of: $0) }
        var pages: [ExpandedPage]
        if order.isEmpty {
            pages = shown.map { .activity($0.id) }
            if !hidden.contains(.home) { pages.append(.home) }
        } else {
            pages = pageList.flatMap { kind -> [ExpandedPage] in
                switch kind {
                case .home: hidden.contains(.home) ? [] : [.home]
                case .part(let part): shown.filter { $0.part == part }.map { .activity($0.id) }
                }
            }
            // What pops up for a moment has no place of its own.
            pages += shown.filter { $0.part?.hasPage != true }.map { .activity($0.id) }
        }
        return pages.isEmpty ? [.home] : pages
    }

    // MARK: - Home

    /// The tools on Home now.
    public var homeTools: [HomeTool] { chosenTools.filter(canUse) }

    /// Whether the part the tool belongs to is on.
    public func canUse(_ tool: HomeTool) -> Bool { tool.part.map(isOn) ?? true }

    /// Every tool, those on Home first and in their order.
    public var toolList: [HomeTool] { chosenTools + HomeTool.allCases.filter { !chosenTools.contains($0) } }

    /// A tool that comes to Home goes to the end of its row.
    public mutating func set(_ tool: HomeTool, onHome: Bool) {
        if !onHome { chosenTools.removeAll { $0 == tool } } else if !chosenTools.contains(tool) { chosenTools.append(tool) }
    }

    /// Back to the row Lilt comes with.
    public mutating func forgetTools() { chosenTools = HomeTool.atFirst }

    public mutating func move(_ tool: HomeTool, to index: Int) {
        guard let from = chosenTools.firstIndex(of: tool), chosenTools.indices.contains(index), from != index else { return }
        chosenTools.insert(chosenTools.remove(at: from), at: index)
    }
}

extension HomeTool {
    /// Which of `tools` have room for their words in a row `room` wide. The others show only their symbol, `narrow`
    /// wide. The last ones lose their words first. The timers have several buttons and keep them all.
    public static func withWords(_ tools: [HomeTool], wide: (HomeTool) -> Double, narrow: Double, gap: Double, room: Double) -> Set<HomeTool> {
        var words = Set(tools)
        func width() -> Double {
            tools.reduce(0) { $0 + (words.contains($1) ? wide($1) : narrow) } + gap * Double(max(0, tools.count - 1))
        }
        for tool in tools.reversed() where tool != .timers && width() > room { words.remove(tool) }
        return words
    }
}
