import SwiftUI
import AppKit

// MARK: - Pointer cursor

/// Shows the pointing-hand cursor over a clickable view. Uses the native
/// pointer API where the OS has it (macOS 15+) and a hover push/pop before.
struct PointerCursorModifier: ViewModifier {
    var isActive: Bool = true

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            let style: PointerStyle? = isActive ? .link : nil
            content.pointerStyle(style)
        } else {
            content.onHover { inside in
                guard isActive else { return }
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }
}

extension View {
    /// Finger pointer while the mouse is over this view.
    func pointerCursor(_ isActive: Bool = true) -> some View {
        modifier(PointerCursorModifier(isActive: isActive))
    }
}

// MARK: - Button styles

enum InteractiveButtonKind {
    case secondary, prominent, plain
}

/// One button style with three looks. All of them show the pointing hand,
/// lift slightly on hover, and press in on click. Disabled buttons do none
/// of that.
struct InteractiveButtonStyle: ButtonStyle {
    let kind: InteractiveButtonKind

    func makeBody(configuration: Configuration) -> some View {
        InteractiveButtonBody(configuration: configuration, kind: kind)
    }
}

private struct InteractiveButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: InteractiveButtonKind

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var lifted: Bool { hovering && isEnabled }
    private var pressed: Bool { configuration.isPressed && isEnabled }

    var body: some View {
        styled
            // Any SF Symbol inside the button bounces when it is pressed.
            .symbolEffect(.bounce, options: .speed(1.4), value: reduceMotion ? false : pressed)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .pointerCursor(isEnabled)
            .animation(.spring(response: 0.25, dampingFraction: 0.72), value: lifted)
            .animation(.easeOut(duration: 0.1), value: pressed)
    }

    @ViewBuilder
    private var styled: some View {
        let shape = RoundedRectangle(cornerRadius: AppTheme.radiusS, style: .continuous)
        switch kind {
        case .prominent:
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background { shape.fill(AppTheme.accentGradient) }
                .overlay { shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7) }
                .shadow(color: AppTheme.accent.opacity(lifted ? 0.45 : 0.22), radius: lifted ? 11 : 4, y: lifted ? 5 : 2)
                .scaleEffect(pressed ? 0.96 : (lifted ? 1.03 : 1))
                .offset(y: lifted && !pressed ? -1 : 0)
                .opacity(isEnabled ? 1 : 0.45)

        case .secondary:
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(lifted ? AppTheme.accent : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background { shape.fill(lifted ? AppTheme.accent.opacity(0.12) : Color.primary.opacity(0.06)) }
                .overlay { shape.strokeBorder(lifted ? AppTheme.accent.opacity(0.55) : Color.primary.opacity(0.14), lineWidth: 0.8) }
                .shadow(color: Color.black.opacity(lifted ? 0.14 : 0.04), radius: lifted ? 7 : 2, y: lifted ? 3 : 1)
                .scaleEffect(pressed ? 0.96 : (lifted ? 1.02 : 1))
                .offset(y: lifted && !pressed ? -1 : 0)
                .opacity(isEnabled ? 1 : 0.45)

        case .plain:
            configuration.label
                .opacity(isEnabled ? (pressed ? 0.6 : (lifted ? 0.82 : 1)) : 0.5)
        }
    }
}

extension ButtonStyle where Self == InteractiveButtonStyle {
    static var interactive: InteractiveButtonStyle { InteractiveButtonStyle(kind: .secondary) }
    static var interactiveProminent: InteractiveButtonStyle { InteractiveButtonStyle(kind: .prominent) }
    static var interactivePlain: InteractiveButtonStyle { InteractiveButtonStyle(kind: .plain) }
}

// MARK: - Tilt (depth on hover)

/// Tilts a view a few degrees toward the pointer, with perspective, so small
/// interactive items feel like they have depth. Meant for compact items such
/// as tabs and list rows, not large forms.
struct TiltOnHover: ViewModifier {
    var maxDegrees: Double = 4

    @State private var size: CGSize = .zero
    @State private var pointer: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tiltY: Double {
        guard !reduceMotion, let pointer, size.width > 0 else { return 0 }
        return ((pointer.x / size.width) - 0.5) * 2 * maxDegrees
    }

    private var tiltX: Double {
        guard !reduceMotion, let pointer, size.height > 0 else { return 0 }
        return -((pointer.y / size.height) - 0.5) * 2 * maxDegrees
    }

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { size = proxy.size }
                        .onChange(of: proxy.size) { _, newSize in size = newSize }
                }
            }
            .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.7), value: pointer)
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): pointer = location
                case .ended: pointer = nil
                }
            }
    }
}

extension View {
    func tiltOnHover(maxDegrees: Double = 4) -> some View {
        modifier(TiltOnHover(maxDegrees: maxDegrees))
    }
}

// MARK: - Background

/// A soft, slowly drifting two-colour glow behind a screen, in the current
/// theme's accent colours. Sits behind everything and takes no input.
struct AppBackground: View {
    @State private var drift = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            AppTheme.canvas
            Circle()
                .fill(AppTheme.accent.opacity(0.14))
                .frame(width: 440, height: 440)
                .blur(radius: 90)
                .offset(x: drift ? -250 : -170, y: drift ? -210 : -150)
            Circle()
                .fill(AppTheme.accentSecondary.opacity(0.12))
                .frame(width: 400, height: 400)
                .blur(radius: 90)
                .offset(x: drift ? 300 : 220, y: drift ? 230 : 160)
        }
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 12).repeatForever(autoreverses: true)) { drift = true }
        }
    }
}

// MARK: - Native control cursor

/// SwiftUI's standard controls (bordered buttons, toggles, pop-up menus,
/// segmented pickers, steppers) are real AppKit controls that keep the arrow
/// cursor. This watches the mouse and switches to the pointing hand while it
/// is over an enabled one. Text fields keep their text cursor.
enum CursorAssist {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        for window in NSApp.windows { window.acceptsMouseMovedEvents = true }
        _ = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            (note.object as? NSWindow)?.acceptsMouseMovedEvents = true
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            if let window = event.window, let root = window.contentView?.superview ?? window.contentView {
                let point = root.convert(event.locationInWindow, from: nil)
                if let hit = root.hitTest(point), isClickable(hit) {
                    // After AppKit has finished its own cursor update for this event.
                    DispatchQueue.main.async { NSCursor.pointingHand.set() }
                }
            }
            return event
        }
    }

    private static func isClickable(_ view: NSView) -> Bool {
        var current: NSView? = view
        var depth = 0
        while let candidate = current, depth < 6 {
            if candidate is NSTextField || candidate is NSTextView { return false }
            if candidate is NSButton || candidate is NSSegmentedControl || candidate is NSSwitch || candidate is NSStepper {
                return (candidate as? NSControl)?.isEnabled ?? false
            }
            current = candidate.superview
            depth += 1
        }
        return false
    }
}

// MARK: - Theme picker

/// Four swatches; the choice is saved and applied across the app.
struct ThemePicker: View {
    @AppStorage("appTheme") private var themeRaw = ThemeChoice.aurora.rawValue

    var body: some View {
        HStack(spacing: 12) {
            ForEach(ThemeChoice.allCases) { theme in
                let selected = theme.rawValue == themeRaw
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { themeRaw = theme.rawValue }
                } label: {
                    VStack(spacing: 6) {
                        Circle()
                            .fill(LinearGradient(colors: [theme.accent, theme.accentSecondary], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 34, height: 34)
                            .overlay { Circle().strokeBorder(Color.white.opacity(0.6), lineWidth: 1) }
                            .shadow(color: theme.accent.opacity(selected ? 0.55 : 0.2), radius: selected ? 9 : 3, y: 3)
                        Text(theme.displayName).font(.caption).fontWeight(selected ? .semibold : .regular)
                    }
                    .padding(8)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? theme.accent.opacity(0.14) : Color.clear)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? theme.accent : Color.clear, lineWidth: 1.2)
                    }
                }
                .buttonStyle(.interactivePlain)
                .tiltOnHover(maxDegrees: 8)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Dynamic icon chip

/// A rounded-square, gradient icon tile. The symbol bounces when `isActive`
/// flips (for example on hover), and is left still under Reduce Motion.
struct IconChip: View {
    let systemName: String
    var isActive: Bool = false
    var size: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .fill(AppTheme.accentGradient)
            }
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.3), lineWidth: 0.7)
            }
            .shadow(color: AppTheme.accent.opacity(isActive ? 0.5 : 0.25), radius: isActive ? 8 : 4, y: 2)
            .scaleEffect(isActive ? 1.06 : 1)
            .symbolEffect(.bounce, options: .speed(1.3), value: reduceMotion ? false : isActive)
            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: isActive)
    }
}

/// Picks a fitting symbol for a card from its title, so every card in the app
/// gets an icon without each call site naming one. Unknown titles get a
/// neutral stack icon.
enum IconCatalog {
    private static let rules: [(keywords: [String], symbol: String)] = [
        (["lint"], "checklist"),
        (["export", "output"], "square.and.arrow.up.fill"),
        (["sign", "notariz", "certificate"], "signature"),
        (["compliance", "risk", "audit", "control"], "checkmark.shield.fill"),
        (["conflict", "warning", "problem", "error"], "exclamationmark.triangle.fill"),
        (["drift", "update", "version"], "arrow.triangle.2.circlepath"),
        (["telemetry", "device"], "waveform.path.ecg"),
        (["fleet", "baseline"], "square.grid.3x3.fill"),
        (["finding"], "magnifyingglass"),
        (["privacy", "pppc", "permission"], "hand.raised.fill"),
        (["notification"], "bell.badge.fill"),
        (["extension"], "puzzlepiece.extension.fill"),
        (["background", "login"], "clock.badge.checkmark.fill"),
        (["preference", "setting", "configur"], "slider.horizontal.3"),
        (["ai", "assistant", "recommend", "troubleshoot"], "sparkles"),
        (["scan", "search", "find"], "magnifyingglass.circle.fill"),
        (["history", "build", "package"], "shippingbox.fill"),
        (["template"], "doc.on.doc.fill"),
        (["summary", "payload"], "list.bullet.rectangle.fill"),
        (["key", "model", "login", "credential"], "key.fill")
    ]

    static func symbol(for title: String) -> String {
        let lower = title.lowercased()
        for rule in rules where rule.keywords.contains(where: { lower.contains($0) }) {
            return rule.symbol
        }
        return "rectangle.stack.fill"
    }
}

// MARK: - Entrance animation

/// Fades and slides an item up when it first appears, a little later for
/// each later index so a list builds in sequence. Skipped under Reduce Motion.
struct StaggeredAppear: ViewModifier {
    let index: Int

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .blur(radius: shown || reduceMotion ? 0 : 4)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.85).delay(Double(min(index, 12)) * 0.04)) {
                    shown = true
                }
            }
    }
}

extension View {
    func staggeredAppear(_ index: Int = 0) -> some View {
        modifier(StaggeredAppear(index: index))
    }
}

// MARK: - Glass panel

/// A Liquid Glass panel on macOS 26 and later, a frosted material before
/// that, and a solid surface when the person has turned on Reduce
/// Transparency. Use it sparingly, for the main navigation layer.
struct GlassPanel: ViewModifier {
    var cornerRadius: CGFloat = 16

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(AppTheme.surface, in: shape)
                .overlay { shape.strokeBorder(AppTheme.border, lineWidth: 0.8) }
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay { shape.strokeBorder(Color.white.opacity(0.3), lineWidth: 0.8) }
                .shadow(color: Color.black.opacity(0.06), radius: 10, y: 4)
        }
    }
}

extension View {
    func glassPanel(cornerRadius: CGFloat = 16) -> some View {
        modifier(GlassPanel(cornerRadius: cornerRadius))
    }
}
