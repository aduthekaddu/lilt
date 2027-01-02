import Foundation
import LiltletKit

/// What `lilt plugin` writes and prints. Running the program of a Liltlet is left to the command itself.
public enum PluginCommand {
    public enum Language: String, CaseIterable, Sendable { case sh, python }

    /// A Liltlet to start from: a glass of water to count, a way to go, and two buttons.
    public struct Starter: Equatable, Sendable {
        public var manifest: LiltletManifest
        /// By their names. The program is the manifest's.
        public var files: [String: String]

        /// `words` is its name, as in "Tea time" or tea-time.
        public init(_ words: String, language: Language) throws(LiltletProblem) {
            let parts = words.split { !($0.isLetter || $0.isNumber) }
            let id = parts.joined(separator: "-").folding(options: .diacriticInsensitive, locale: nil).lowercased()
            guard LiltletManifest.isID(id) else { throw LiltletProblem("", "\(words) is no name for a Liltlet. Use 1 to 40 letters, digits and hyphens, such as tea-time.") }
            let name = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            func quoted(_ text: String) -> String { String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self) }
            let text = """
                {
                    "lilt": \(LiltletManifest.version),
                    "id": \(quoted(id)),
                    "name": \(quoted(name)),
                    "description": "Counts the glasses of water you drank today",
                    "author": "",
                    "version": "1.0",
                    "symbol": "drop.fill",
                    "accent": "#5AC8FA",
                    "run": \(quoted(id)),
                    "access": { "internet": false, "folders": [], "stays": false }
                }

                """
            manifest = try LiltletManifest.read(Data(text.utf8))
            files = [LiltletManifest.fileName: text, id: language == .sh ? Self.shell : Self.python]
        }

        private static let shell = #"""
            #!/bin/sh
            # Lilt starts this program when its page opens, and writes it a line for each thing that happens there:
            #   {"event":"open"}   {"event":"press","id":"drink"}   {"event":"close"}
            # Each line that this program writes is a card, and takes the place of the one before it.
            # What can be on a card: https://github.com/aduthekaddu/lilt/blob/main/docs/liltlets.md
            # To try it: lilt plugin check . && lilt plugin add .

            goal=8
            # The one folder that it may write in.
            file="$LILT_DATA/$(date +%F)"

            while read -r line; do
                glasses=$(cat "$file" 2>/dev/null || echo 0)
                case $line in
                    *'"id":"drink"'*) glasses=$((glasses + 1)) ;;
                    *'"id":"undo"'*) [ "$glasses" -gt 0 ] && glasses=$((glasses - 1)) ;;
                esac
                echo "$glasses" > "$file"

                left=$((goal - glasses))
                if [ "$left" -gt 0 ]; then words="$left more to go"; else words="That is enough for today"; fi
                share=$(awk "BEGIN { s = $glasses / $goal; print (s > 1 ? 1 : s) }")
                printf '{"card":{"title":"Water","subtitle":"%s","value":"%s","body":[' "$words" "$glasses"
                printf '{"type":"gauges","gauges":[{"label":"of %s glasses","value":%s}]},' "$goal" "$share"
                printf '{"type":"buttons","buttons":[{"title":"Drink one","id":"drink","symbol":"plus","style":"prominent"},{"title":"Take one back","id":"undo"}]}]}}\n'
            done

            """#

        private static let python = #"""
            #!/usr/bin/env python3
            # Lilt starts this program when its page opens, and writes it a line for each thing that happens there:
            #   {"event":"open"}   {"event":"press","id":"drink"}   {"event":"close"}
            # Each line that this program writes is a card, and takes the place of the one before it.
            # What can be on a card: https://github.com/aduthekaddu/lilt/blob/main/docs/liltlets.md
            # To try it: lilt plugin check . && lilt plugin add .
            import datetime, json, os, sys

            GOAL = 8

            for line in sys.stdin:
                event = json.loads(line)
                # The one folder that it may write in.
                path = os.path.join(os.environ["LILT_DATA"], str(datetime.date.today()))
                try:
                    with open(path) as file:
                        glasses = int(file.read())
                except (OSError, ValueError):
                    glasses = 0
                if event.get("id") == "drink":
                    glasses += 1
                elif event.get("id") == "undo":
                    glasses = max(0, glasses - 1)
                with open(path, "w") as file:
                    file.write(str(glasses))

                card = {
                    "title": "Water",
                    "subtitle": f"{GOAL - glasses} more to go" if glasses < GOAL else "That is enough for today",
                    "value": str(glasses),
                    "body": [
                        {"type": "gauges", "gauges": [{"label": f"of {GOAL} glasses", "value": min(1, glasses / GOAL)}]},
                        {"type": "buttons", "buttons": [
                            {"title": "Drink one", "id": "drink", "symbol": "plus", "style": "prominent"},
                            {"title": "Take one back", "id": "undo"},
                        ]},
                    ],
                }
                print(json.dumps({"card": card}), flush=True)

            """#
    }

    /// A card as letters, for the terminal.
    public static func text(_ card: LiltletCard, width: Int = 64) -> String {
        func spread(_ left: String, _ right: String?) -> String {
            guard let right else { return left }
            return left + String(repeating: " ", count: max(2, width - left.count - right.count)) + right
        }
        func bar(_ share: Double) -> String {
            let full = Int((share * 12).rounded())
            return String(repeating: "█", count: full) + String(repeating: "░", count: 12 - full)
        }
        func title(_ button: LiltletButton) -> String {
            switch button.target {
            case .press(let id): "[\(button.title)] \(id)"
            case .link(let link): "[\(button.title)] \(link)"
            case .copy: "[\(button.title)] copies"
            }
        }
        var lines = [spread(card.title, card.value)]
        if let subtitle = card.subtitle { lines.append(subtitle) }
        for block in card.body {
            lines.append("")
            switch block.kind {
            case .rows(let rows):
                lines += rows.map { row in spread((row.isOn.map { $0 ? "● " : "○ " } ?? "") + [row.title, row.detail].compactMap { $0 }.joined(separator: "  "), row.value) }
            case .gauges(let gauges):
                lines += gauges.map { "\(bar($0.value))  \($0.text ?? "\(Int(($0.value * 100).rounded()))%")  \($0.label)" }
            case .chart(let chart):
                if chart.label != nil || chart.text != nil { lines.append(spread(chart.label ?? "", chart.text)) }
                let marks = Array("▁▂▃▄▅▆▇█"), step = max(1, Int((Double(chart.values.count) / Double(width)).rounded(.up)))
                lines.append(String(stride(from: 0, to: chart.values.count, by: step).map { marks[Int((chart.shares[$0] * 7).rounded())] }))
            case .buttons(let buttons): lines.append(buttons.map(title).joined(separator: "   "))
            case .input(let input): lines.append("› \(input.text ?? input.placeholder)")
            case .text(let text): lines += text
            }
        }
        return lines.map { $0.isEmpty ? "" : "  " + $0 }.joined(separator: "\n")
    }
}
