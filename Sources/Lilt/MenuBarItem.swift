import AppKit
import LiltCore
import SwiftUI

/// What the menu bar item looks like and offers.
@MainActor
enum MenuBarItem {
    /// A display with the island hanging from its top edge. A template, so it takes the menu
    /// bar's colour, light, dark or tinted.
    static func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { bounds in
            let display = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 3.25, width: 14.5, height: 11.5), xRadius: 2.75, yRadius: 2.75)
            display.lineWidth = 1.5
            display.stroke()
            // The app's own silhouette, small.
            let island = IslandShape(IslandGeometry(width: 8, height: 4.75, topRadius: 1, bottomRadius: 2.25))
            let place = CGRect(x: bounds.minX, y: 3.25, width: bounds.width, height: 4.75)
            NSBezierPath(cgPath: island.path(in: place).cgPath).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Lilt"
        return image
    }

    static func menu(target: AppDelegate) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "") {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = target
        }
        add("Open Island", #selector(AppDelegate.openIsland))
        add("Settings…", #selector(AppDelegate.openSettings), key: ",")
        add("Hide Island", #selector(AppDelegate.toggleHidden(_:)))
        menu.addItem(.separator())
        add("Welcome to Lilt", #selector(AppDelegate.showWelcome))
        add("About Lilt", #selector(AppDelegate.showAbout))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Lilt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }
}
