import AppKit
import ImageIO
import LiltCore
import PDFKit
import SwiftUI

/// The small pictures of what the island works on: the file as it was, and what was made of it. They are here for as
/// long as their activity is, and made off the main thread at the size they are shown in.
@MainActor @Observable
final class FilePictures {
    static let shared = FilePictures()
    /// Same workaround as `IslandViewState`.
    @ObservationIgnored private let _$observationRegistrar = StoreThenNotifyRegistrar()

    struct Pictures {
        var before: NSImage?
        var after: NSImage?
        var tint: Color?
    }

    private(set) var pictures: [ActivityID: Pictures] = [:]
    /// Those of what is on the island now. A picture that comes too late finds its activity gone from here.
    @ObservationIgnored private var reads: [ActivityID: Task<Void, Never>] = [:]
    /// Pixels of the longer side: the picture on the largest open island, on a Retina display.
    private nonisolated static let side = 480

    subscript(_ id: ActivityID) -> Pictures? { pictures[id] }

    /// Reads the first of its files, unless that was asked for before.
    func want(_ work: FileWork) {
        let id = work.activityID
        guard reads[id] == nil, let path = work.files.first else { return }
        reads[id] = Task {
            if let picture = await Self.read(URL(fileURLWithPath: path, isDirectory: false)), reads[id] != nil { store(before: picture, for: id) }
        }
    }

    func store(before picture: NSImage, for id: ActivityID) {
        pictures[id, default: Pictures()].before = picture
        pictures[id]?.tint = ArtworkProvider.tint(of: picture)
    }

    /// Reads what was made of it. The picture of the original is there when this returns, so that one can become the other.
    func read(_ made: URL, for work: FileWork) async -> NSImage? {
        await reads[work.activityID]?.value
        return await Self.read(made)
    }

    func store(after picture: NSImage, for id: ActivityID) {
        pictures[id, default: Pictures()].after = picture
        // The colour of the subject, not of the wall behind it.
        pictures[id]?.tint = ArtworkProvider.tint(of: picture)
    }

    func forget(_ id: ActivityID) {
        reads[id] = nil
        pictures[id] = nil
    }

    private static func read(_ url: URL) async -> NSImage? {
        let picture = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: draw(url)) }
        }
        return picture.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    private nonisolated static func draw(_ url: URL) -> CGImage? {
        let name = url.lastPathComponent
        if FileTransformPlan.isImage(name) {
            return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                UprightPicture.pixels(of: $0) <= UprightPicture.mostPixels ? UprightPicture.read($0, side: side) : nil
            }
        }
        if FileTransformPlan.isVideo(name) { return MediaShrinker.poster(url, side: side) }
        guard FileTransformPlan.isPDF(name), let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        return page.thumbnail(of: CGSize(width: side, height: side), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

// MARK: - The picture

/// The file a transform works on, in the wings and on the open page. On the page the cutout comes off its background,
/// and the words that were read light up, the first time that is seen.
struct FileWorkPicture: View {
    let work: FileWork
    let isOpen: Bool
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize
    @LocalState private var isRevealed = false
    /// 1 while the subject is off the page, on its way to its place on it.
    @LocalState private var lift = 0.0

    private var pictures: FilePictures.Pictures? { FilePictures.shared[work.activityID] }
    private var isCutout: Bool { work.kind == .removeBackground && work.isDone && pictures?.after != nil }

    var body: some View {
        let radius = isOpen ? openSize.scale(13) : 5
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        GeometryReader { proxy in
            ZStack {
                shape.fill(Color.white.opacity(isOpen ? 0.06 : 0.12))
                if let picture = pictures?.before ?? pictures?.after {
                    let size = Self.fitted(picture.size, in: proxy.size, inset: isOpen ? openSize.scale(7) : 0, fills: !isOpen)
                    content(picture, size: size)
                        .frame(width: size.width, height: size.height)
                } else {
                    Image(systemName: work.kind.symbol)
                        .font(.system(size: isOpen ? openSize.scale(26) : 10, weight: .semibold))
                        .foregroundStyle(LiltStyle.secondary)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(isOpen ? 0.08 : 0), lineWidth: 0.75) }
        // Not before the page is there to be looked at.
        .task(id: isOpen && work.isDone) { await reveal() }
    }

    private func reveal() async {
        guard isOpen, work.isDone, !isRevealed else { return }
        guard let motion, !motion.reduceMotion else {
            withAnimation(.easeOut(duration: 0.2)) { isRevealed = true }
            return
        }
        // The island is still opening when the result was already waiting.
        try? await Task.sleep(for: .seconds(0.2))
        guard !Task.isCancelled else { return }
        let up = motion.spring(.content), down = motion.spring(.open)
        withAnimation(.easeOut(duration: 0.45)) { isRevealed = true }
        withAnimation(.spring(response: up.response, dampingFraction: up.dampingRatio)) { lift = 1 }
        try? await Task.sleep(for: .seconds(0.42))
        withAnimation(.spring(response: down.response * 1.3, dampingFraction: 0.72)) { lift = 0 }
    }

    @ViewBuilder private func content(_ picture: NSImage, size: CGSize) -> some View {
        if isCutout, let after = pictures?.after {
            cutout(picture, after)
        } else {
            image(picture)
                .opacity(work.isWorking || work.isDone ? 1 : 0.45)
                .overlay {
                    if isOpen, work.isWorking, !work.isWaiting { Sweep() }
                    if isOpen, work.kind == .makeGIF, let made = work.made.first {
                        MovingPicture(path: made).clipShape(RoundedRectangle(cornerRadius: openSize.scale(5), style: .continuous))
                    }
                    if isOpen, let reading = work.reading { FoundPlaces(reading: reading, tint: tint, size: size, isShown: isRevealed) }
                }
        }
    }

    private var tint: Color { accent ?? LiltStyle.defaultAccent }

    private func cutout(_ before: NSImage, _ after: NSImage) -> some View {
        let isBare = isRevealed || !isOpen
        return ZStack {
            Checker(side: openSize.scale(5)).opacity(isBare && isOpen ? 1 : 0)
            image(before)
                .blur(radius: isBare ? openSize.scale(9) : 0)
                .opacity(isBare ? 0 : 1)
            // A rim of light, as the subject leaves the page.
            image(after).colorMultiply(.black).colorInvert()
                .blur(radius: openSize.scale(2.5))
                .opacity(0.9 * lift)
                .scaleEffect(1 + 0.085 * lift)
            image(after)
                .shadow(color: .black.opacity(isOpen ? 0.25 + 0.3 * lift : 0), radius: openSize.scale(2 + 7 * lift), y: openSize.scale(1 + 5 * lift))
                .scaleEffect(1 + 0.07 * lift)
        }
    }

    private func image(_ picture: NSImage) -> some View {
        Image(nsImage: picture).resizable().interpolation(.high)
            .clipShape(RoundedRectangle(cornerRadius: isOpen ? openSize.scale(5) : 0, style: .continuous))
    }

    /// The whole picture on the page, and its middle in the wing.
    static func fitted(_ picture: CGSize, in space: CGSize, inset: CGFloat, fills: Bool) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return space }
        let across = max(1, space.width - 2 * inset) / picture.width, down = max(1, space.height - 2 * inset) / picture.height
        let scale = fills ? max(across, down) : min(across, down)
        return CGSize(width: picture.width * scale, height: picture.height * scale)
    }
}

/// A band of light that goes over a picture while it is worked on. It is drawn only there and then.
private struct Sweep: View {
    @Environment(\.islandMotion) private var motion
    private static let period = 1.7

    var body: some View {
        if motion?.reduceMotion != true {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let time = context.date.timeIntervalSinceReferenceDate / Self.period
                GeometryReader { proxy in
                    let reach = proxy.size.width + proxy.size.height, place = time - time.rounded(.down)
                    LinearGradient(colors: [.clear, .white.opacity(0.16), .white.opacity(0.42), .white.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: reach * 0.42, height: reach * 1.5)
                        .rotationEffect(.degrees(18))
                        .position(x: reach * (1.5 * place - 0.3), y: proxy.size.height / 2)
                        .blendMode(.plusLighter)
                }
            }
            .clipped()
            .allowsHitTesting(false)
        }
    }
}

/// What is see-through in a picture, as quiet as the page it is on.
private struct Checker: View {
    let side: CGFloat

    var body: some View {
        Canvas { context, size in
            var squares = Path()
            for row in 0..<Int((size.height / side).rounded(.up)) {
                for column in stride(from: row % 2, to: Int((size.width / side).rounded(.up)), by: 2) {
                    squares.addRect(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side))
                }
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.05)))
            context.fill(squares, with: .color(.white.opacity(0.055)))
        }
        .clipShape(RoundedRectangle(cornerRadius: side, style: .continuous))
    }
}

/// A GIF that plays where it is shown, and rests with Reduce Motion.
private struct MovingPicture: NSViewRepresentable {
    let path: String
    @Environment(\.islandMotion) private var motion

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            view.setContentHuggingPriority(.init(1), for: axis)
            view.setContentCompressionResistancePriority(.init(1), for: axis)
        }
        Task { [path] in
            let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: URL(fileURLWithPath: path)) }.value
            view.image = data.flatMap(NSImage.init(data:))
        }
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) { view.animates = motion?.reduceMotion != true }
}

/// Where words and codes were found: the words are marked line after line, as one reads them, and a code gets corners.
private struct FoundPlaces: View {
    let reading: FileReading
    let tint: Color
    let size: CGSize
    let isShown: Bool
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let isStill = motion?.reduceMotion == true
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(reading.areas.enumerated()), id: \.offset) { index, area in
                let frame = frame(area)
                RoundedRectangle(cornerRadius: min(2, frame.height / 3), style: .continuous)
                    .fill(tint.opacity(0.42))
                    .frame(width: max(2, frame.width), height: max(1.5, frame.height))
                    .scaleEffect(x: isShown || isStill ? 1 : 0, anchor: .leading)
                    .offset(x: frame.minX, y: frame.minY)
                    .animation(.easeOut(duration: 0.28).delay(isStill ? 0 : 0.5 * Double(index) / Double(reading.areas.count)), value: isShown)
            }
            ForEach(Array(reading.codes.compactMap(\.area).enumerated()), id: \.offset) { _, area in
                let frame = frame(area).insetBy(dx: -4, dy: -4)
                Corners(reach: min(12, min(frame.width, frame.height) / 3))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(isShown || isStill ? 1 : 1.35)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(false)
    }

    private func frame(_ area: PictureArea) -> CGRect {
        CGRect(x: area.x * size.width, y: area.y * size.height, width: area.width * size.width, height: area.height * size.height)
    }
}

private struct Corners: Shape {
    let reach: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1), (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1), (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
        ]
        for (corner, x, y) in corners {
            path.move(to: CGPoint(x: corner.x + x * reach, y: corner.y))
            path.addArc(tangent1End: corner, tangent2End: CGPoint(x: corner.x, y: corner.y + y * reach), radius: min(4, reach / 2))
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + y * reach))
        }
        return path
    }
}

// MARK: - The wings and the page

/// How far it is, in the trailing wing: a ring once that is known, and a mark when it is over.
struct FileWorkMark: View {
    let work: FileWork
    let tint: Color

    var body: some View {
        switch work.phase {
        // Nothing moves while it waits its turn, which can be minutes.
        case .working where work.isWaiting: Image(systemName: "hourglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(LiltStyle.secondary)
        case .working(let share?): ProgressRing(progress: share, color: tint, lineWidth: 2.5).frame(width: 16, height: 16)
        case .working(nil): ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 16, height: 16)
        case .made, .read: Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(LiltStyle.timer)
        }
    }
}

/// The page of a transform: the picture, what is done with it, and its buttons. What was made can be dragged out.
struct FileWorkExpanded: View {
    let activity: Activity
    let work: FileWork
    let send: (IslandEvent) -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.selectedControl) private var selected
    /// The size under the finger, while the bar is dragged, or where VoiceOver brought it without the keys.
    @LocalState private var wanted: Int64?

    /// Where the finger or the keys have moved the slider, and nil while it is at the size the copy has.
    private var moved: Int64? { if case .size(let size) = selected { wanted ?? size } else { wanted } }
    private var title: String { moved.map { "Fit in \(FileWork.size($0))" } ?? work.title }
    private var detail: String { moved.flatMap { work.sizes?.words(for: $0) } ?? work.detail }
    private var saving: FileSaving? { work.saving.map { FileSaving(before: $0.before, after: moved ?? $0.after) } }

    var body: some View {
        HStack(spacing: openSize.scale(16)) {
            SharedSlot(activity: activity, role: .picture, stage: .expanded)
                .overlay {
                    if !work.made.isEmpty {
                        ShelfPickup(files: work.made.map { ShelfItem(path: $0, name: ($0 as NSString).lastPathComponent, isDirectory: work.kind == .splitPDF) })
                            .help("Drag it to where you need it")
                    }
                }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: openSize.scale(8)) {
                    // One size gives way to the next at once, as the finger moves.
                    InPlaceSwap(key: moved == nil ? work.title : "") {
                        Text(title).font(.system(size: openSize.scale(15), weight: .semibold)).foregroundStyle(LiltStyle.primary)
                    }
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { actions?.endActivity(activity.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(IslandButtonStyle(size: 22))
                        .help(work.isWorking ? "Stop" : "Dismiss")
                        .accessibilityLabel(work.isWorking ? "Stop \(work.title)" : "Dismiss \(work.title)")
                }
                InPlaceSwap(key: moved == nil ? work.detail : "") {
                    Text(detail).font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(LiltStyle.secondary)
                }
                .lineLimit(work.actions.isEmpty ? 4 : work.reading == nil ? 2 : 1)
                .truncationMode(work.reading?.text.isEmpty == false ? .tail : .middle)
                .padding(.top, openSize.scale(2))
                if let note = work.reading?.note {
                    Text(note).font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(LiltStyle.tertiary).lineLimit(1)
                }
                Spacer(minLength: openSize.scale(4))
                // Once a file is smaller, the bar that was full goes back to what is left of it.
                if let share = work.progress ?? saving?.share {
                    HStack(spacing: openSize.scale(8)) {
                        SizeBar(share: share, sizes: work.slider?.sizes, size: moved ?? work.slider?.size ?? 0, color: accent ?? LiltStyle.defaultAccent, wanted: $wanted, send: send) {
                            actions?.resizeFile(activity.id, $0)
                        }
                        Text(saving.map { "−\($0.percent)%" } ?? "\(Int((share * 100).rounded()))%")
                            .font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(LiltStyle.secondary)
                            .lineLimit(1)
                            .frame(width: openSize.scale(38), alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                    .padding(.bottom, openSize.scale(11))
                }
                if !work.actions.isEmpty {
                    HStack(spacing: openSize.scale(6)) {
                        ForEach(work.actions) { ActionButton(activityID: activity.id, action: $0) }
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .viewsFileWork(activity.id)
    }
}

/// How far a transform is, and then how much is left of the file. Where another size can be had, the bar becomes a
/// slider: a knob comes out at the size the file has, and a drag along the bar makes it that large instead.
private struct SizeBar: View {
    let share: Double
    let sizes: SizeChoice?
    /// Where the knob is.
    let size: Int64
    let color: Color
    @Binding var wanted: Int64?
    let send: (IslandEvent) -> Void
    let choose: (Int64) -> Void
    @LocalState private var isNear = false
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.selectedControl) private var selected

    private var knob: CGFloat { openSize.scale(12) }
    private var hasKeys: Bool { if case .size = selected { true } else { false } }
    /// The size that the keys chose.
    private var keyed: Int64? { if case .size(let size) = selected { size } else { nil } }

    var body: some View {
        let place = sizes?.position(of: wanted ?? size) ?? share, spring = (motion ?? MotionSystem()).spring(.micro)
        GeometryReader { proxy in
            let room = max(1, proxy.size.width - knob)
            ProgressBar(progress: sizes == nil ? place : Double((knob / 2 + room * place) / max(1, proxy.size.width)), color: color, isHeld: wanted != nil)
                .overlay(alignment: .leading) {
                    if sizes != nil {
                        Circle().fill(LiltStyle.primary)
                            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                            .frame(width: knob, height: knob)
                            .overlay { if hasKeys { Circle().strokeBorder(LiltStyle.primary, lineWidth: 2).padding(-openSize.scale(4)) } }
                            .scaleEffect(wanted != nil ? 1.25 : isNear ? 1.12 : 1)
                            .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: wanted != nil || isNear)
                            .offset(x: room * place)
                            .transition(motion?.reduceMotion == true ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                    }
                }
                // The bar keeps up with the finger.
                .transaction { if wanted != nil { $0.animation = nil } }
                .contentShape(Rectangle().inset(by: -openSize.scale(8)))
                .onHover { isNear = $0 && sizes != nil }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // A press on the knob that stays there changes nothing.
                        let isHeld = abs(value.startLocation.x - knob / 2 - room * (sizes?.position(of: size) ?? 0)) < knob
                        guard let sizes, wanted != nil || !isHeld || abs(value.translation.width) > 2 else { return }
                        let bytes = sizes.bytes(at: (value.location.x - knob / 2) / room)
                        guard bytes != wanted else { return }
                        if sizes.isLandmark(bytes) { actions?.tick() }
                        wanted = bytes
                    }
                    .onEnded { _ in
                        if let wanted { choose(wanted) }
                        wanted = nil
                    }, including: sizes == nil ? .none : .all)
        }
        .frame(height: openSize.scale(5))
        // The result is replaced or gone.
        .onChange(of: sizes == nil) { wanted = nil }
        // The keys go on from the size of the copy or their own.
        .onChange(of: selected) { wanted = nil }
        .help(sizes == nil ? "" : "Drag for another size")
        .accessibilityRepresentation {
            if let sizes {
                let place = sizes.position(of: wanted ?? size)
                // VoiceOver goes one step up or down. Where that is, the keys know too.
                Slider(value: Binding(get: { place }, set: { if $0 != place { step(along: sizes, larger: $0 > place) } }), in: 0...1, step: 0.05) { Text("Size") }
                    .accessibilityValue(FileWork.size(wanted ?? size))
                    .accessibilityAction(named: "Make it this size") {
                        if let wanted = wanted ?? keyed { choose(wanted) }
                        wanted = nil
                    }
            } else {
                ProgressView(value: share)
            }
        }
    }

    /// With the keys on the slider VoiceOver moves their size, so that Return makes the one that is shown.
    private func step(along sizes: SizeChoice, larger: Bool) {
        if hasKeys { return send(.stepSize(larger: larger)) }
        let from = wanted ?? size, next = sizes.step(from: from, larger: larger)
        if next != from { wanted = next }
    }
}

/// A result stays for as long as somebody looks at it.
private struct FileWorkViewer: ViewModifier {
    let id: ActivityID
    @Environment(\.islandActions) private var actions

    func body(content: Content) -> some View {
        content
            .onAppear { actions?.viewFileWork(id, true) }
            .onDisappear { actions?.viewFileWork(id, false) }
    }
}

extension View {
    func viewsFileWork(_ id: ActivityID) -> some View { modifier(FileWorkViewer(id: id)) }
}
