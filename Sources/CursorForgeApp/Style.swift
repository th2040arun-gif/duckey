import AppKit
import CursorCore
import SwiftUI

/// Visual language: cute, toy-like game UI. Deep slate-teal world, big soft
/// panels, chunky rounded type, and fat pill buttons with thick white
/// outlines, a hard drop shadow and a glossy highlight.
/// The app's colour schemes, chosen in Settings → App.
enum Palette: String, CaseIterable, Identifiable {
    case system, pink, teal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "Match macOS accent colour"
        case .pink: "Bubblegum Pink"
        case .teal: "Ocean Teal"
        }
    }

    static var current: Palette {
        Palette(rawValue: UserDefaults.standard.string(forKey: Pref.palette) ?? "") ?? .system
    }

    struct Colors {
        let night, panel, panelHigh, primary, primaryDeep, secondary, secondaryDeep, cream, outline, muted: Color
    }

    /// Builds a full palette from the accent colour chosen in
    /// System Settings → Appearance: dark backgrounds tinted with its hue,
    /// the accent itself for buttons, and a neighbouring hue as second accent.
    private static func fromSystemAccent() -> Colors {
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemPink
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        accent.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let hue = Double(h), sat = Double(s)
        // Graphite (no colour) gets neutral greys instead of a tinted palette.
        let tint = sat < 0.15 ? 0.0 : 1.0
        func c(_ hh: Double, _ ss: Double, _ bb: Double) -> Color {
            Color(hue: (hh + 1).truncatingRemainder(dividingBy: 1), saturation: ss, brightness: bb)
        }
        let primary = c(hue, max(sat, 0.15 * tint), max(Double(b), 0.82))
        return Colors(
            night: c(hue, 0.55 * tint, 0.19),
            panel: c(hue, 0.50 * tint, 0.28),
            panelHigh: c(hue, 0.48 * tint, 0.36),
            primary: primary,
            primaryDeep: c(hue, max(sat, 0.15 * tint), max(Double(b), 0.82) * 0.78),
            secondary: c(hue + 0.10, 0.55 * max(tint, 0.3), 0.95),
            secondaryDeep: c(hue + 0.10, 0.60 * max(tint, 0.3), 0.75),
            cream: c(hue, 0.06 * tint, 1.0),
            outline: primary,
            muted: c(hue, 0.28 * tint, 0.85))
    }

    var colors: Colors {
        switch self {
        case .system:
            Self.fromSystemAccent()
        case .pink:
            Colors(night: Color(hex: 0x3A1530), panel: Color(hex: 0x53203F), panelHigh: Color(hex: 0x682A50),
                   primary: Color(hex: 0xFF62A8), primaryDeep: Color(hex: 0xD63A80),
                   secondary: Color(hex: 0xA67CFF), secondaryDeep: Color(hex: 0x7A50DE),
                   cream: Color(hex: 0xFFF0F6), outline: Color(hex: 0xFF4D98), muted: Color(hex: 0xEDB3CE))
        case .teal:
            Colors(night: Color(hex: 0x1C343B), panel: Color(hex: 0x264852), panelHigh: Color(hex: 0x2E5763),
                   primary: Color(hex: 0x17C9D3), primaryDeep: Color(hex: 0x0C9AA6),
                   secondary: Color(hex: 0xFF3F8E), secondaryDeep: Color(hex: 0xD6266F),
                   cream: Color(hex: 0xFFF5E1), outline: Color(hex: 0x2FB4EA), muted: Color(hex: 0x9DBAC2))
        }
    }
}

enum Saku {
    private static var c: Palette.Colors { Palette.current.colors }

    static var night: Color { c.night }          // window background
    static var panel: Color { c.panel }          // big rounded panels
    static var panelHigh: Color { c.panelHigh }  // headers inside panels, slots
    static let line = Color.white.opacity(0.07)

    // "teal" is the primary accent and "pink" the secondary one; the actual
    // colours come from the chosen palette.
    static var teal: Color { c.primary }
    static var tealDeep: Color { c.primaryDeep }
    static var pink: Color { c.secondary }
    static var pinkDeep: Color { c.secondaryDeep }
    static let sand = Color(hex: 0xDDB977)
    static let sandDeep = Color(hex: 0xB98A3E)
    static let grey = Color(hex: 0xC2C6C8)
    static let greyDeep = Color(hex: 0x989DA0)
    static var cream: Color { c.cream }
    static var sky: Color { c.outline }

    static let text = Color.white
    static var muted: Color { c.muted }

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .black, design: .rounded) }
    static func body(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { .system(size: size, weight: weight, design: .rounded) }
}

/// Kept for code that still refers to the original brand colours.
enum Brand {
    static var coral: Color { Saku.sand }
    static var pink: Color { Saku.pink }
    static var plum: Color { Saku.night }
    static var gradient: LinearGradient { LinearGradient(colors: [Saku.teal, Saku.tealDeep], startPoint: .top, endPoint: .bottom) }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Buttons

/// Button roles. `teal` = primary accent, `pink` = secondary accent (the actual
/// colours come from the palette), `sand` = neutral, `grey` = quiet.
enum ChunkyColor {
    case teal, pink, sand, grey

    var fill: Color { [Saku.teal, Saku.pink, Saku.sand, Saku.grey][index] }
    var deep: Color { [Saku.tealDeep, Saku.pinkDeep, Saku.sandDeep, Saku.greyDeep][index] }
    /// Neutral and quiet buttons are drawn as subtle bordered buttons, not solid colour.
    var isFilled: Bool { self == .teal || self == .pink }
    private var index: Int { switch self { case .teal: 0; case .pink: 1; case .sand: 2; case .grey: 3 } }
}

/// Flat button: one solid colour, no gradient, highlight, border or shadow.
/// Accent buttons use the theme's main colour; the others use a flat, slightly
/// lighter shade of the panel colour. Pressing just darkens it a little.
struct AppButtonStyle: ButtonStyle {
    var color: ChunkyColor = .teal
    var size: CGFloat = 13
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: size * 0.5, style: .continuous)
        configuration.label
            .font(.system(size: size, weight: .semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.white)
            .padding(.horizontal, size * 1.05)
            .padding(.vertical, size * 0.5)
            // Accent buttons are glass tinted with the theme colour; the others are clear glass.
            .background(shape.fill(color.isFilled ? Saku.teal.opacity(0.55) : .clear))
            .modifier(GlassModifier(shape: shape, shadow: false))
            .overlay(shape.fill(.black.opacity(pressed ? 0.18 : 0)))
            .opacity(enabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.1), value: pressed)
    }
}

// MARK: - Type

/// Chunky title with a solid outline, like a sticker.
struct OutlinedText: View {
    let text: String
    var size: CGFloat = 30
    var fill: Color = .white
    var stroke: Color = Saku.sky
    var width: CGFloat = 4

    var body: some View {
        let label = Text(text).font(Saku.display(size))
        ZStack {
            ForEach(0..<16, id: \.self) { i in
                let a = Double(i) / 16 * 2 * .pi
                label.foregroundStyle(stroke).offset(x: cos(a) * width, y: sin(a) * width)
            }
            label.foregroundStyle(fill)
        }
        .padding(width)
    }
}

/// Section heading: "» CURSORS" in heavy rounded caps with a soft glow.
struct SectionTitle: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Text("»").font(Saku.display(26))
            Text(text.uppercased()).font(Saku.display(26))
        }
        .foregroundStyle(.white)
        .shadow(color: .white.opacity(0.45), radius: 6)
        .shadow(color: Saku.teal.opacity(0.35), radius: 14)
    }
}

/// Small quiet tag, e.g. "13 designs". Tinted for accent colours, neutral otherwise.
struct Chip: View {
    let systemImage: String
    let text: String
    var color: ChunkyColor = .sand

    var body: some View {
        let tint: Color = color.isFilled ? color.fill : .white
        Label(text, systemImage: systemImage)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(color.isFilled ? tint : .white.opacity(0.85))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(color.isFilled ? 0.16 : 0.08)))
            .overlay(Capsule().strokeBorder(tint.opacity(color.isFilled ? 0.45 : 0.16), lineWidth: 1))
    }
}

/// Big soft rounded panel, the main container of the layout.
struct Panel<Content: View>: View {
    var padding: CGFloat = 24
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(cornerRadius: 30)
    }
}

// MARK: - Glass

/// AppKit blur, for the window backdrop (`.behindWindow` blurs the desktop
/// behind the window; `.withinWindow` blurs the window's own content).
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

/// The frosted backdrop behind every Duckey surface: the desktop shows through
/// a blur, tinted with the palette, with soft colour glows for the glass
/// panels on top to refract.
struct GlassBackdrop: View {
    /// How much of the palette tint covers the blur (0 = clear glass).
    var tint: Double = 0.55
    var glows = true

    var body: some View {
        ZStack {
            VisualEffect()
            LinearGradient(colors: [Saku.night.opacity(tint), Saku.panel.opacity(tint * 0.8)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if glows {
                GeometryReader { geo in
                    let s = max(geo.size.width, geo.size.height)
                    Circle().fill(Saku.teal.opacity(0.35))
                        .frame(width: s * 0.55).blur(radius: s * 0.12)
                        .position(x: geo.size.width * 0.15, y: geo.size.height * 0.1)
                    Circle().fill(Saku.pink.opacity(0.25))
                        .frame(width: s * 0.5).blur(radius: s * 0.12)
                        .position(x: geo.size.width * 0.95, y: geo.size.height * 0.95)
                }
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

/// A pane of frosted glass: blurs what's behind it, with a faint white
/// sheen, a light-catching rim brighter at the top, and a soft drop shadow.
struct GlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var shadow = true

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(tint?.opacity(0.22) ?? .white.opacity(0.06))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.08), .white.opacity(0.18)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1)
            )
            .clipShape(shape)
            .shadow(color: .black.opacity(shadow ? 0.22 : 0), radius: 18, y: 8)
    }
}

extension View {
    func glass(cornerRadius: CGFloat, tint: Color? = nil, shadow: Bool = true) -> some View {
        modifier(GlassModifier(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                               tint: tint, shadow: shadow))
    }

    func glassCircle(tint: Color? = nil, shadow: Bool = true) -> some View {
        modifier(GlassModifier(shape: Circle(), tint: tint, shadow: shadow))
    }
}

// MARK: - Theme colour

extension LoadedTheme {
    /// The theme's own colour (average of the arrow art), used for accents.
    var tint: Color {
        guard let cursor = cursors.first(where: { $0.names.contains(KnownCursors.arrow) }) ?? cursors.first,
              let frame = cursor.frameImages.first,
              let rgb = Self.averageColor(of: frame) else { return Saku.teal }
        let ns = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.usingColorSpace(.sRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        guard s > 0.18 else { return Saku.teal }
        return Color(hue: Double(h), saturation: min(max(Double(s), 0.55), 0.85), brightness: min(max(Double(b), 0.75), 0.95))
    }

    private static func averageColor(of image: CGImage) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var r = 0.0, g = 0.0, b = 0.0, weight = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[i + 3]) / 255
            guard alpha > 0.5 else { continue }
            let (pr, pg, pb) = (Double(pixels[i]) / 255 / alpha, Double(pixels[i + 1]) / 255 / alpha, Double(pixels[i + 2]) / 255 / alpha)
            let lum = 0.299 * pr + 0.587 * pg + 0.114 * pb
            guard lum > 0.12, lum < 0.95 else { continue }
            r += pr; g += pg; b += pb; weight += 1
        }
        guard weight > 0 else { return nil }
        return (r / weight, g / weight, b / weight)
    }
}
