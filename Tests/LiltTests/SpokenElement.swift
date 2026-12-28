import AppKit

/// One thing VoiceOver finds in a view, as macOS hands it over.
@MainActor
struct SpokenElement {
    let node: NSObject
    let role: NSAccessibility.Role?
    /// Its name and what it holds now, in the order VoiceOver reads them.
    var words: String {
        [text("accessibilityLabel"), text("accessibilityValueDescription") ?? text("accessibilityValue")]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
    }
    /// On the screen, or where the screen would be for a window off it.
    let frame: CGRect

    /// How many tests are reading now.
    private static var readers = 0

    /// Everything under `view`. SwiftUI makes its elements only for an assistive app, which announces
    /// itself by setting this attribute on the application. The last reader takes it back, so that the
    /// other tests run without it. The elements arrive with the view's next update.
    static func all(in view: NSView) async -> [SpokenElement] {
        readers += 1
        announce(true)
        defer {
            readers -= 1
            if readers == 0 { announce(false) }
        }
        await until(looks: 100) { view.accessibilityChildren()?.isEmpty == false }
        return (view.accessibilityChildren() ?? []).flatMap(elements)
    }

    /// By name, because the method is deprecated and has no successor for this attribute.
    private static func announce(_ on: Bool) {
        NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                                     with: on as NSNumber, with: "AXEnhancedUserInterface")
    }

    private static func elements(under element: Any) -> [SpokenElement] {
        guard let node = element as? NSObject else { return [] }
        let dynamic = node as AnyObject
        return [SpokenElement(node: node, role: dynamic.accessibilityRole?() ?? nil, frame: dynamic.accessibilityFrame?() ?? .zero)]
            + ((dynamic.accessibilityChildren?() ?? nil) ?? []).flatMap(elements)
    }

    /// SwiftUI's elements answer AppKit's accessibility messages without declaring the protocol.
    private func text(_ message: String) -> String? {
        let selector = NSSelectorFromString(message)
        guard node.responds(to: selector) else { return nil }
        return node.perform(selector)?.takeUnretainedValue() as? String
    }

    func can(_ action: Selector) -> Bool {
        node.responds(to: action) && (node as AnyObject).isAccessibilitySelectorAllowed?(action) == true
    }

    func press() { _ = (node as AnyObject).accessibilityPerformPress?() }
    func increase() { _ = (node as AnyObject).accessibilityPerformIncrement?() }
    func decrease() { _ = (node as AnyObject).accessibilityPerformDecrement?() }
}
