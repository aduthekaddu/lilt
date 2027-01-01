import AppKit
import Carbon.HIToolbox
@testable import LiltCore
import SwiftUI
import Testing
@testable import Lilt

@MainActor
@Suite("Input probe", .serialized)
struct ZZInputProbe {
    private func source(_ id: String) -> TISInputSource? {
        let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
        return list?.first
    }

    private func field(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView { return text }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    private func type(_ name: String, _ keys: [(CGKeyCode, CGEventFlags)]) async throws {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        controller.watchClicks = { _ in nil }
        let window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        controller.onKeyboardFocus = nil
        window.panel.setFrameOrigin(NSPoint(x: 100, y: 100))
        window.show()
        var ledger = AgentLedger()
        let key = AgentSessionKey(agent: .claude, id: "s")
        for effect in ledger.reduce(.hook(AgentHookEvent(key: key, kind: .prompt("Go")), requestID: nil, isInFront: false), now: Date()) {
            if case .publish(let activity, let alert) = effect { controller.send(.upsert(activity, alert: alert)) }
        }
        controller.send(.command(.expand))
        controller.send(.selectPage(.activity(AgentLedger.activityID)))
        window.panel.claimKey()
        print("PROBE \(name): key window \(window.panel.isKeyWindow), composes \(window.panel.composes())")
        for (code, flags) in keys {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { print("PROBE no event"); return }
            down.flags = flags
            guard let event = NSEvent(cgEvent: down) else { print("PROBE no NSEvent"); return }
            if controller.model.isEditing, let text = field(in: window.panel.contentView) {
                text.keyDown(with: event)
                print("PROBE \(name): key \(code) '\(event.characters ?? "nil")' to the field: '\(text.string)' marked \(text.hasMarkedText())")
            } else {
                let keeps = window.panel.keeps(event)
                print("PROBE \(name): key \(code) '\(event.characters ?? "nil")' on the page, kept \(keeps), draft '\(controller.state.agentDesk.draft(for: key).words)'")
            }
        }
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(300))
            let text = field(in: window.panel.contentView)
            print("PROBE \(name): field '\(text?.string ?? "none")' marked \(text?.hasMarkedText() ?? false), draft '\(controller.state.agentDesk.draft(for: key).words)'")
        }
        if let text = field(in: window.panel.contentView), let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), let event = NSEvent(cgEvent: down) {
            text.keyDown(with: event)
            try await Task.sleep(for: .milliseconds(500))
            print("PROBE \(name): after one more a: '\(text.string)' marked \(text.hasMarkedText()), draft '\(controller.state.agentDesk.draft(for: key).words)'")
        }
        controller.send(.command(.collapse))
        window.panel.contentView = nil
        window.panel.close()
    }

    @Test func letters() async throws {
        try await type("plain", [(40, []), (0, [])])
        try await type("accent", [(14, .maskAlternate), (14, [])])
        let before = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        for id in ["com.apple.inputmethod.Kotoeri.RomajiTyping", "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese"] {
            guard let japanese = source(id) else { print("PROBE no source \(id)"); continue }
            print("PROBE \(id): enable \(TISEnableInputSource(japanese)), select \(TISSelectInputSource(japanese))")
        }
        try await Task.sleep(for: .seconds(2))
        if let now = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let id = TISGetInputSourceProperty(now, kTISPropertyInputSourceID) {
            print("PROBE current source: \(Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue())")
        }
        try await type("japanese, both on the page", [(40, []), (0, [])])
        try await type("japanese, one on the page", [(40, [])])
        if let before { TISSelectInputSource(before) }
    }
}
