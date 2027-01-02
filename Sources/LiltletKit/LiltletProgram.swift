import Dispatch
import Foundation

/// The little that a Liltlet written in Swift needs: it hears from Lilt and shows cards.
///
///     Liltlet.run { event in
///         if event == .press("add") { count += 1 }
///         Liltlet.show(LiltletCard(title: "\(count) cups", body: [.buttons([LiltletButton("One more", id: "add")])]))
///     }
@MainActor
public enum Liltlet {
    /// What Lilt says about the Mac, as the sandbox hides the user's settings.
    public struct Surroundings: Sendable {
        /// Where it may keep files. Nothing else can be written.
        public var folder: URL
        public var locale: Locale
        public var uses24Hours: Bool

        init(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
            folder = URL(fileURLWithPath: environment["LILT_DATA"] ?? NSTemporaryDirectory(), isDirectory: true)
            locale = Locale(identifier: environment["LILT_LOCALE"] ?? "en_US")
            uses24Hours = environment["LILT_HOURS"] == "24"
        }
    }

    public static let surroundings = Surroundings()

    public static func show(_ card: LiltletCard) { send(.card(card)) }
    /// Says what is wrong with the line that was typed last.
    public static func refuse(_ reason: String) { send(.refuse(reason)) }

    private static func send(_ message: LiltletMessage) {
        // Lilt is gone, and nobody reads any more.
        do { try FileHandle.standardOutput.write(contentsOf: message.line) } catch { exit(0) }
    }

    /// Hands over each event on the main queue, and ends the program when Lilt closes the connection.
    public static func run(_ hear: @escaping @MainActor (LiltletEvent) -> Void) -> Never {
        signal(SIGPIPE, SIG_IGN)
        let input = Thread {
            while let line = readLine() {
                guard let event = LiltletEvent(Data(line.utf8)) else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { hear(event) } }
            }
            DispatchQueue.main.async { exit(0) }
        }
        input.start()
        dispatchMain()
    }
}
