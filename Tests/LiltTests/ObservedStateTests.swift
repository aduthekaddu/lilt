import AppKit
import Testing
@testable import Lilt
import LiltCore

/// The rule the island's views rely on: when an observer of `IslandViewState` or `ArtworkProvider`
/// is told of a change, the new value is already stored. SwiftUI may render views while it is being
/// told, and a view rendered then must draw the new value, or it keeps the old one until the next
/// change (the stale Now Playing page).
///
/// `declaredRegistrarStoresOnIslandState` is the loud check. The `@Observable` macro applies
/// `StoreThenNotifyRegistrar` because the property is named `_$observationRegistrar`. That is
/// observed compiler behaviour, not a documented extension point.
@MainActor
@Suite("Island state reaches its views")
struct ObservedStateTests {
    private static let registrarMissing = Comment(rawValue: [
        "IslandViewState told a reader before the new value was stored.",
        "StoreThenNotifyRegistrar is installed by declaring _$observationRegistrar, which the @Observable macro uses in current Swift 6 compilers.",
        "That is observed compiler behaviour, not a documented extension point.",
        "A toolchain that stops calling the declared registrar puts this object back on notify-before-store, and the open Now Playing page can keep the previous track.",
    ].joined(separator: " "))
    private static let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)

    /// Assigns `value` to one property and checks that a view rendered while being told sees it.
    private func expectStoredFirst<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<IslandViewState, Value>, _ value: Value,
                                                     sourceLocation: SourceLocation = #_sourceLocation) {
        let state = IslandViewState(notch: Self.notch)
        #expect(state[keyPath: keyPath] != value, "pick a value that changes it", sourceLocation: sourceLocation)
        let view = EagerRenderer { state[keyPath: keyPath] }
        state[keyPath: keyPath] = value
        #expect(view.shown == value, sourceLocation: sourceLocation)
        #expect(view.renders == 2, sourceLocation: sourceLocation)
    }

    /// Assignment and in-place change, through the real `IslandViewState`. Fails if the macro
    /// no longer calls the declared registrar and the standard one still notifies first.
    @Test func declaredRegistrarStoresOnIslandState() {
        let state = IslandViewState(notch: Self.notch)
        let shown = EagerRenderer { state.presentation }
        let next = Presentation.expanded(page: .home, activity: nil)
        state.presentation = next
        #expect(shown.shown == next, Self.registrarMissing)
        let revision = EagerRenderer { state.revision }
        state.revision += 1
        #expect(revision.shown == 1, Self.registrarMissing)
    }

    @Test func everyPropertyTheViewsReadIsStoredBeforeTheyAreTold() {
        let activity = Activity(id: "a", source: "test", priority: .active,
                                content: .generic(GenericContent(title: "Building", symbol: "hammer")), startedAt: Date())
        expectStoredFirst(\.presentation, .expanded(page: .activity("a"), activity: activity))
        expectStoredFirst(\.presentation, .peek(activity))
        expectStoredFirst(\.geometry, IslandGeometry(width: 400, height: 180, topRadius: 10, bottomRadius: 32, shadow: 1))
        expectStoredFirst(\.contentSize, CGSize(width: 400, height: 180))
        expectStoredFirst(\.isBreathing, true)
        expectStoredFirst(\.openHUD, HUDState(kind: .volume, level: 0.5))
        expectStoredFirst(\.pages, [PageLabel(page: .home, activity: nil)])
        expectStoredFirst(\.visualizerMode, .still)
        expectStoredFirst(\.highContrast, !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        expectStoredFirst(\.reduceTransparency, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        expectStoredFirst(\.surface, .glass)
        expectStoredFirst(\.accent, ActivityColor(red: 1, green: 0, blue: 0))
        expectStoredFirst(\.openSize, .large)
        expectStoredFirst(\.glassMounted, true)
        expectStoredFirst(\.notch, NotchMetrics(width: 200, height: 38, hasNotch: true))
        expectStoredFirst(\.motion, MotionSystem(preset: .lively, reduceMotion: true))
        expectStoredFirst(\.revision, 3)
        expectStoredFirst(\.reportsMorphFrames, true)
    }

    /// Changes in place (`+=`, appending) take another accessor than assignment does.
    @Test func inPlaceChangesAreStoredBeforeTheViewsAreTold() {
        let state = IslandViewState(notch: Self.notch)
        let revision = EagerRenderer { state.revision }
        let pages = EagerRenderer { state.pages }
        state.revision += 1
        state.pages.append(PageLabel(page: .home, activity: nil))
        #expect(revision.shown == 1)
        #expect(pages.shown == [PageLabel(page: .home, activity: nil)])
    }

    /// The controller publishes a new presentation inside the silhouette's spring, together with the
    /// geometry and the revision. Every view rendered on the way sees the new values.
    @Test func theControllerPublishesEachPresentationBeforeViewsAreTold() {
        let controller = IslandController(notch: Self.notch, behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let content = EagerRenderer { PageShown(controller.state.presentation) }
        let root = EagerRenderer { (controller.state.presentation.kind, controller.state.geometry) }
        func activity(_ title: String) -> Activity {
            Activity(id: "nowplaying", source: "nowplaying", priority: .active,
                     content: .nowPlaying(NowPlayingContent(title: title, artist: "Artist", isPlaying: true, elapsedAnchor: Date())),
                     startedAt: Date())
        }
        controller.send(.upsert(activity("One"), alert: true))
        #expect(content.shown == PageShown(controller.model.presentation))
        controller.send(.command(.expand))
        controller.send(.upsert(activity("Two"), alert: true))
        #expect(content.shown == PageShown(controller.model.presentation))
        #expect(content.shown.track?.title == "Two")
        #expect(root.shown.0 == .expanded)
        #expect(root.shown.1 == controller.state.geometry)
    }

    private static func image(_ white: Double) -> NSImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<4 { for y in 0..<4 { rep.setColor(NSColor(deviceRed: white, green: white, blue: white, alpha: 1), atX: x, y: y) } }
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.addRepresentation(rep)
        return image
    }

    /// The cover reads the face and the image cache; a new track stores its image, then asks for it.
    @Test func artworkIsStoredBeforeTheCoverIsTold() {
        let artwork = ArtworkProvider()
        let cover = EagerRenderer { CoverShown(artwork) }
        let cached = EagerRenderer { artwork.image("b") != nil }
        artwork.store(Self.image(0.2), for: "a")
        artwork.want("a", holdPrevious: true)
        #expect(cover.shown == CoverShown(face: .artwork("a"), hasImage: true, hasTint: true))
        artwork.store(Self.image(0.8), for: "b")
        #expect(cached.shown)
        artwork.want("b", holdPrevious: true)
        #expect(cover.shown == CoverShown(face: .artwork("b"), hasImage: true, hasTint: true))
        // A cover not stored yet keeps the previous one; the report of nothing playing ends the hold.
        artwork.want("c", holdPrevious: true)
        #expect(cover.shown == CoverShown(face: .artwork("b"), hasImage: true, hasTint: true))
        artwork.endHold()
        #expect(cover.shown == CoverShown(face: .placeholder, hasImage: false, hasTint: false))
        artwork.store(Self.image(0.5), for: "c")
        #expect(cover.shown == CoverShown(face: .artwork("c"), hasImage: true, hasTint: true))
    }

    /// Evicting covers no one shows any more is a change of the cache too.
    @Test func evictionIsStoredBeforeTheCacheIsRead() {
        let artwork = ArtworkProvider()
        let first = EagerRenderer { artwork.image("1") != nil }
        for id in 1...4 {
            artwork.store(Self.image(Double(id) / 6), for: "\(id)")
            artwork.want("\(id)", holdPrevious: true)
        }
        // Three covers are kept; "1" went when the fourth arrived.
        #expect(artwork.image("1") == nil)
        #expect(first.shown == false)
    }
}
