import SwiftUI

/// Reusable terminal-style log pane: monospaced, auto-scrolling, selectable.
struct TerminalConsoleView: View {
    let lines: [String]
    var placeholder = "Output will appear here…"
    var height: CGFloat = 260

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if lines.isEmpty {
                        Text(placeholder)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.gray)
                    }
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(color(for: line))
                            .textSelection(.enabled)
                            .id(index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .onChange(of: lines.count) { _, _ in
                if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .frame(height: height)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Terminal output")
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("$") { return .white }
        if line.hasPrefix("[error]") { return .red }
        if line.hasPrefix("[warn]") || line.hasPrefix("[cancelled]") { return .yellow }
        if line.hasPrefix("[") { return .cyan }
        return .green
    }
}
