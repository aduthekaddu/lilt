import AppKit

// Writing to a helper that just exited must not terminate the app.
signal(SIGPIPE, SIG_IGN)

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
