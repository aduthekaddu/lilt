import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// Throwaway designs of the quick line.
struct LabState {
    var name: String
    var typed: String
    var ghost: String = ""
    var symbol: String = "equal"
    var tint: Color = LiltStyle.defaultAccent
    var title: String = ""
    var detail: String = ""
    var key: String = "Copy"
    var pills: [(String, String)] = []
    var mood: CompanionMood = .curious

    @MainActor static let all: [LabState] = [
        LabState(name: "empty", typed: "", ghost: "Type anything", title: "", pills: [("percent", "18% of 240"), ("timer", "25m tea"), ("ruler", "5 km in miles"), ("clock", "3pm in Tokyo")], mood: .calm),
        LabState(name: "answer", typed: "18% of 240", title: "43.2", detail: "18% × 240", pills: [("plus", "240 + 18% = 283.2"), ("minus", "240 − 18% = 196.8")]),
        LabState(name: "timer", typed: "25m tea", symbol: "timer", tint: LiltStyle.timer, title: "Tea, 25 min", detail: "Rings at 5:42 PM", key: "Start", pills: [("note.text", "Keep as a note")]),
        LabState(name: "half", typed: "saf", ghost: "ari", symbol: "safari.fill", title: "Safari", detail: "App", key: "Open", pills: [("doc.on.clipboard", "safe travels, see you on…"), ("text.quote", "safety-note")]),
        LabState(name: "convert", typed: "5 km in miles", symbol: "ruler", tint: LiltStyle.rest, title: "3.10686 mi", detail: "5 kilometres", pills: [("ruler", "5,000 m"), ("ruler", "16,404 ft")]),
        LabState(name: "long", typed: "(1,234,567.89 + 98,765,432.10) × 12.5% + 1,000,000 − 250,000 / 4 of all that was typed", title: "13,437,500.000125", detail: "(1,234,567.89 + 98,765,432.1) × 12.5% + 1,000,000 − 250,000 ÷ 4", pills: []),
    ]
}

/// A: rows, as a launcher has them.
struct LabA: View {
    let s: LabState
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "character.cursor.ibeam").font(.system(size: 15, weight: .semibold)).foregroundStyle(LiltStyle.tertiary)
                typed(s, size: 17, weight: .medium)
            }
            .padding(.horizontal, 11).frame(height: 36).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.white.opacity(0.10)))
            ForEach(0..<3, id: \.self) { row in
                let isFirst = row == 0 && !s.title.isEmpty
                let pill = s.title.isEmpty ? row : row - 1
                HStack(spacing: 9) {
                    if isFirst {
                        Image(systemName: s.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(s.tint).frame(width: 20)
                        Text(s.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        Text(s.detail).font(.system(size: 11.5, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                        Spacer(minLength: 0)
                        Text("⏎ " + s.key).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(LiltStyle.secondary)
                    } else if s.pills.indices.contains(pill) {
                        Image(systemName: s.pills[pill].0).font(.system(size: 12, weight: .semibold)).foregroundStyle(LiltStyle.secondary).frame(width: 20)
                        Text(s.pills[pill].1).font(.system(size: 13, weight: .medium)).foregroundStyle(LiltStyle.primary.opacity(0.85))
                        Spacer(minLength: 0)
                    }
                }
                .lineLimit(1).padding(.horizontal, 8).frame(height: 27)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(isFirst ? 0.13 : 0)))
            }
        }
    }
}

/// B: a paper tape. The line is the last on it.
struct LabB: View {
    let s: LabState
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach([("1,299 − 15%", "1,104.15"), ("1104.15 / 3", "368.05")], id: \.0) { line in
                HStack {
                    Text(line.0).foregroundStyle(LiltStyle.tertiary)
                    Spacer()
                    Text(line.1).foregroundStyle(LiltStyle.secondary)
                }
                .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit().frame(height: 24)
            }
            Rectangle().fill(.white.opacity(0.10)).frame(height: 1).padding(.vertical, 5)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                typed(s, size: 21, weight: .semibold)
                Spacer(minLength: 0)
                if !s.title.isEmpty { Text(s.title).font(.system(size: 21, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(s.tint).lineLimit(1).layoutPriority(1) }
            }
            .frame(height: 34)
            HStack(spacing: 6) {
                ForEach(s.pills, id: \.1) { pillView($0) }
                Spacer(minLength: 0)
            }
            .frame(height: 26).padding(.top, 4)
        }
    }
}

/// C: Pip reads along, one large answer, and the other readings in a strip.
struct LabC: View {
    let s: LabState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PipView(mood: s.mood, tint: CompanionSkin.obsidian.primaryColor, gaze: CompanionGaze.looking(dx: 60, dy: 0, radius: 100), size: 32)
                typed(s, size: 19, weight: .semibold)
            }
            .frame(height: 34)
            HStack(spacing: 12) {
                if s.title.isEmpty {
                    Text("Sums, units, time zones, timers, notes, apps and your own snippets.").font(.system(size: 12, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                    Spacer(minLength: 0)
                } else {
                    Image(systemName: s.symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(s.tint)
                        .frame(width: 34, height: 34).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(s.tint.opacity(0.18)))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.title).font(.system(size: 21, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white).minimumScaleFactor(0.6)
                        Text(s.detail).font(.system(size: 11, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Text("⏎ " + s.key).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(s.tint)
                        .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(s.tint.opacity(0.2))).fixedSize()
                }
            }
            .padding(.horizontal, 10).frame(height: 54).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.08)))
            HStack(spacing: 6) {
                ForEach(s.pills, id: \.1) { pillView($0) }
                Spacer(minLength: 0)
            }
            .frame(height: 26)
        }
    }
}

/// D: the line answers in place, right after the words.
struct LabD: View {
    let s: LabState
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                typed(s, size: 25, weight: .semibold).fixedSize(horizontal: s.typed.count < 24, vertical: false)
                if !s.title.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: s.symbol).font(.system(size: 15, weight: .heavy)).opacity(0.75)
                        Text(s.title).font(.system(size: 25, weight: .bold, design: .rounded)).monospacedDigit()
                    }
                    .foregroundStyle(s.tint).lineLimit(1).layoutPriority(1)
                }
                Spacer(minLength: 0)
            }
            .minimumScaleFactor(0.7)
            .frame(height: 36)
            HStack(spacing: 6) {
                if !s.title.isEmpty {
                    HStack(spacing: 5) { Text("⏎").opacity(0.7); Text(s.key) }
                        .font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(s.tint)
                        .padding(.horizontal, 11).frame(height: 26).background(Capsule().fill(s.tint.opacity(0.22))).fixedSize()
                    Text(s.detail).font(.system(size: 11.5, weight: .medium)).foregroundStyle(LiltStyle.secondary).lineLimit(1).padding(.horizontal, 4)
                    Spacer(minLength: 0)
                }
                ForEach(s.pills.prefix(s.title.isEmpty ? 4 : 2), id: \.1) { pillView($0) }
                if s.title.isEmpty { Spacer(minLength: 0) }
            }
            .frame(height: 26)
        }
    }
}

@MainActor func typed(_ s: LabState, size: CGFloat, weight: Font.Weight) -> some View {
    HStack(spacing: 0) {
        if s.typed.isEmpty { RoundedRectangle(cornerRadius: 1).fill(LiltStyle.defaultAccent).frame(width: 2, height: size * 1.15).padding(.trailing, 3) }
        Text(s.typed).foregroundStyle(.white)
        if !s.typed.isEmpty { RoundedRectangle(cornerRadius: 1).fill(LiltStyle.defaultAccent).frame(width: 2, height: size * 1.15) }
        Text(s.ghost).foregroundStyle(LiltStyle.tertiary)
    }
    .font(.system(size: size, weight: weight, design: .rounded)).lineLimit(1)
}

@MainActor func pillView(_ pill: (String, String)) -> some View {
    HStack(spacing: 5) {
        Image(systemName: pill.0).font(.system(size: 10, weight: .semibold)).foregroundStyle(LiltStyle.secondary)
        Text(pill.1).lineLimit(1)
    }
    .font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(LiltStyle.primary.opacity(0.9))
    .padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(.white.opacity(0.10)))
}

@MainActor
@Suite("Line lab", .enabled(if: ProcessInfo.processInfo.environment["LILT_GALLERY"] != nil), .serialized)
struct LineLabTests {
    @Test func designs() async throws {
        let notch = GalleryTests.notch
        func island(_ width: Double, _ body: Double, _ content: some View) -> some View {
            let height = notch.height + 6 + body + 14
            let geometry = IslandGeometry(width: width, height: height, topRadius: 10, bottomRadius: 32, shadow: 1)
            return ZStack(alignment: .top) {
                IslandShape(geometry).fill(.black)
                VStack(spacing: 0) {
                    HStack(spacing: 5) {
                        Image(systemName: "house.fill").font(.system(size: 10, weight: .semibold))
                        Text("Home").font(.system(size: 11, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(LiltStyle.secondary).padding(.horizontal, 22).frame(height: notch.height)
                    content.frame(height: body, alignment: .bottom).padding(.horizontal, 22).padding(.top, 6)
                }
                .frame(width: width)
            }
            .frame(width: 540, height: height + 22, alignment: .top)
            .environment(\.colorScheme, .dark)
        }
        for (name, width, body) in [("A", 450.0, 135.0), ("B", 450, 123), ("C", 460, 130), ("D", 460, 71)] {
            let sheet = VStack(spacing: 10) {
                ForEach(LabState.all, id: \.name) { s in
                    switch name {
                    case "A": island(width, body, LabA(s: s))
                    case "B": island(width, body, LabB(s: s))
                    case "C": island(width, body, LabC(s: s))
                    default: island(width, body, LabD(s: s))
                    }
                }
            }
            .background(LinearGradient(colors: [Color(red: 0.30, green: 0.36, blue: 0.52), Color(red: 0.56, green: 0.44, blue: 0.52)], startPoint: .topLeading, endPoint: .bottomTrailing))
            let each = notch.height + 20 + body + 22 + 10
            try await GalleryScene.draw(sheet, canvas: CGSize(width: 540, height: each * Double(LabState.all.count)), to: GalleryTests.folder.appendingPathComponent("design-\(name).png"))
        }
    }
}
