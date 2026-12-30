import AppKit

/// Says whether the Mac reduces motion while `body` runs, whatever this Mac is set to: GitHub's runners do.
/// SwiftUI asks AppKit itself which transitions to replace, so there is nothing of Lilt's to stand in for.
/// It keeps the answer until macOS says that a display option changed.
@MainActor
func withMacReducingMotion<Result>(_ reduces: Bool, _ body: () async throws -> Result) async rethrows -> Result {
    let method = class_getInstanceMethod(NSWorkspace.self, #selector(getter: NSWorkspace.accessibilityDisplayShouldReduceMotion))!
    func announce() {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
    }
    let answer: @convention(block) (AnyObject) -> Bool = { _ in reduces }
    let own = method_setImplementation(method, imp_implementationWithBlock(answer))
    announce()
    defer {
        imp_removeBlock(method_setImplementation(method, own))
        announce()
    }
    return try await body()
}
