import SwiftUI

// Shared look for the menu bar popovers: rounded Liquid Glass cards, capsule glass buttons, a header with a big
// tinted round icon. macOS 26+ uses the real glass APIs; macOS 14–25 falls back to soft filled shapes.

enum GlassMetrics {
    static let cardRadius: CGFloat = 18
    static let popoverPadding: CGFloat = 14
    static let spacing: CGFloat = 10
}

extension View {
    /// A rounded glass card (content padded inside).
    func glassCard(padding: CGFloat = 12, tint: Color? = nil) -> some View {
        modifier(GlassCardModifier(padding: padding, tint: tint))
    }

    /// Capsule glass button; `prominent` fills it with the accent (or `tint`) color.
    @ViewBuilder func glassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                self.buttonStyle(TintedPillStyle(tint: tint ?? .accentColor))
            } else {
                self.buttonStyle(.glass).buttonBorderShape(.capsule).tint(tint)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(tint ?? .accentColor)
            } else {
                self.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(tint)
            }
        }
    }

    /// Glass behind a round/capsule shape (icon badges, chips).
    @ViewBuilder func glassShape<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.background(shape.fill(tint.map { $0.opacity(0.85) } ?? Color.primary.opacity(0.08)))
        }
    }
}

private struct GlassCardModifier: ViewModifier {
    let padding: CGFloat
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: GlassMetrics.cardRadius, style: .continuous)
        if #available(macOS 26, *) {
            content
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(Glass.regular.tint(tint?.opacity(0.18)), in: shape)
        } else {
            content
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(tint?.opacity(0.12) ?? Color.primary.opacity(0.05)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.06)))
        }
    }
}

/// Groups glass views so neighbouring shapes blend like the system's (macOS 26+); a plain stack before.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = GlassMetrics.spacing
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Popover header: a big round tinted icon, a title and an optional subtitle; trailing accessory on the right.
struct GlassHeader<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    var active: Bool = true
    var action: (() -> Void)? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            badge
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
            accessory
        }
    }

    @ViewBuilder private var badge: some View {
        let icon = Image(systemName: symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(active ? Color.white : Color.secondary)
            .frame(width: 46, height: 46)
            .background { if active { TintedOrb(tint: tint) } }
            .glassShape(Circle(), tint: nil, interactive: action != nil)
            .contentShape(Circle())
        if let action {
            Button(action: action) { icon }.buttonStyle(.plain)
        } else {
            icon
        }
    }
}

extension GlassHeader where Accessory == EmptyView {
    init(symbol: String, tint: Color, title: String, subtitle: String? = nil, active: Bool = true, action: (() -> Void)? = nil) {
        self.init(symbol: symbol, tint: tint, title: title, subtitle: subtitle, active: active, action: action) { EmptyView() }
    }
}

/// Small grey caption above a group.
struct GlassSectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// A label/value row (values right-aligned, monospaced digits).
struct GlassValueRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }
}

/// A row with a title and a trailing switch (instead of a checkbox).
struct GlassToggleRow: View {
    let title: String
    var symbol: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            }
            Text(title).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
    }
}

/// Rounded capsule meter (RAM, battery) instead of the flat ProgressView bar.
struct GlassMeter: View {
    let fraction: Double
    var tint: Color = .accentColor
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(tint.gradient)
                    .frame(width: max(8, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 8)
    }
}

/// Prominent capsule: tinted Liquid Glass (macOS 26+) with white text, dimmed while pressed.
struct TintedPillStyle: ButtonStyle {
    let tint: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .glassShape(Capsule(), tint: tint.opacity(enabled ? 1 : 0.4), interactive: true)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// The colored disc behind an active header icon: a gradient of the tint with a light rim and a soft glow.
/// Drawn by hand (not glass tint) so it looks the same whatever the system decides about the window's state.
struct TintedOrb: View {
    let tint: Color
    var body: some View {
        Circle()
            .fill(tint.gradient)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
            .shadow(color: tint.opacity(0.35), radius: 6, y: 2)
    }
}
