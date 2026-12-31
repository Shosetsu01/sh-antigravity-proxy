import SwiftUI

struct LauncherBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if !opaque && contrast != .increased {
                LinearGradient(colors: [.cyan.opacity(0.13), .indigo.opacity(0.06), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [.indigo.opacity(0.16), .clear], center: .topTrailing,
                               startRadius: 0, endRadius: 350)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LauncherSurface: ViewModifier {
    var featured = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: featured ? 21 : 16, style: .continuous)
        let solid = opaque || contrast == .increased
        content
            .background {
                if solid {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    shape.fill(Color(nsColor: .controlBackgroundColor).opacity(scheme == .dark ? 0.72 : 0.82))
                    if featured {
                        shape.fill(LinearGradient(colors: [.cyan.opacity(0.12), .clear, .indigo.opacity(0.08)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.45 : 0.09))
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(solid ? 0 : 0.045), radius: 5, y: 2)
    }
}

@available(macOS 26, *)
private struct GlassAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(enabled ? Color.white : Color.primary.opacity(0.75))
            .padding(.horizontal, 15).frame(minHeight: 34)
            .background(enabled ? Color(red: 0.06, green: 0.34, blue: 0.79) : Color.secondary.opacity(0.13), in: Capsule())
            .background { Capsule().fill(.clear).glassEffect(.regular.interactive(), in: .capsule) }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

struct ActionStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !opaque, contrast != .increased {
            content.buttonStyle(GlassAction())
        } else {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }
}

struct ProfileBarStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !opaque, contrast != .increased {
            content.background {
                Capsule().fill(Color(nsColor: .controlBackgroundColor).opacity(0.35))
                    .glassEffect(.regular, in: .capsule)
            }
        } else {
            content.modifier(LauncherSurface())
        }
    }
}
