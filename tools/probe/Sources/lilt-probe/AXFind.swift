import AppKit
import ApplicationServices

/// Lists an app's accessibility elements with their screen frames (top-left origin), so a
/// scenario can click a control by its label instead of by a guessed coordinate.
enum AXFind {
    struct Element {
        var role: String
        var label: String
        var frame: CGRect
    }

    static func elements(pid: pid_t, matching text: String?) -> [Element] {
        let app = AXUIElementCreateApplication(pid)
        var found: [Element] = []
        var roots: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &roots) == .success,
              let windows = roots as? [AXUIElement] else { return [] }
        for window in windows { walk(window, depth: 0, into: &found) }
        guard let text, !text.isEmpty else { return found }
        return found.filter { $0.label.localizedCaseInsensitiveContains(text) }
    }

    private static func walk(_ element: AXUIElement, depth: Int, into found: inout [Element]) {
        guard depth < 30 else { return }
        let role = string(element, kAXRoleAttribute) ?? "?"
        let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute]
            .compactMap { string(element, $0) }.filter { !$0.isEmpty }.joined(separator: " | ")
        if let frame = frame(of: element), !label.isEmpty {
            found.append(Element(role: role, label: label, frame: frame))
        }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
              let list = children as? [AXUIElement] else { return }
        for child in list { walk(child, depth: depth + 1, into: &found) }
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: point, size: extent)
    }
}
