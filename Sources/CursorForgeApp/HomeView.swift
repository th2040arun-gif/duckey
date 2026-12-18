import CursorCore
import SwiftUI

/// The first page of the main window: one big card per part of Duckey.
struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var wallpapers = WallpaperLibrary.shared
    @ObservedObject var engine = WallpaperEngine.shared
    let open: (MainSection) -> Void

    var body: some View {
        VStack(spacing: 34) {
            VStack(spacing: 8) {
                Logo(size: 34)
                Text("What would you like to customize?")
                    .font(Saku.body(15, .semibold)).foregroundStyle(Saku.muted)
            }
            .cardEntrance(0, from: .top, distance: 40)
            HStack(spacing: 26) {
                HomeCard(title: "Cursors",
                         detail: "\(model.themes.count) theme\(model.themes.count == 1 ? "" : "s")",
                         status: model.activeItem.map { "Applied: \($0.name)" } ?? "Using macOS cursors",
                         live: model.activeItem != nil) {
                    cursorPreview
                } action: { open(.cursors) }
                .cardEntrance(1, from: .leading, distance: 120)

                HomeCard(title: "Wallpapers",
                         detail: "\(wallpapers.wallpapers.count) videos · \(wallpapers.playlists.count) playlist\(wallpapers.playlists.count == 1 ? "" : "s")",
                         status: wallpaperStatus,
                         live: wallpapers.running) {
                    wallpaperPreview
                } action: { open(.wallpapers) }
                .cardEntrance(2, from: .trailing, distance: 120)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var cursorPreview: some View { CursorLogo().frame(width: 132, height: 132) }

    private var wallpaperPreview: some View { WallpaperLogo().frame(width: 132, height: 132) }

    private var wallpaperStatus: String {
        guard wallpapers.running else { return wallpapers.wallpapers.isEmpty ? "Import a video or GIF" : "Stopped" }
        if let reason = engine.pauseReason { return "Paused: \(reason.lowercased())" }
        let name = engine.nowShowing.first.flatMap { wallpapers.wallpaper($0)?.name }
        return name.map { "Playing: \($0)" } ?? "Playing"
    }
}

/// A big clickable card on the home page.
struct HomeCard<Preview: View>: View {
    let title: String
    let detail: String
    let status: String
    let live: Bool
    @ViewBuilder var preview: Preview
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 18) {
                preview.frame(height: 140)
                VStack(spacing: 6) {
                    Text(title.uppercased()).font(Saku.display(30)).foregroundStyle(.white)
                        .shadow(color: .white.opacity(0.35), radius: 6)
                    Text(detail).font(Saku.body(13, .semibold)).foregroundStyle(Saku.muted)
                }
                Chip(systemImage: live ? "bolt.fill" : "moon.zzz.fill", text: status, color: live ? .pink : .sand)
                Label("Open", systemImage: "arrow.right")
                    .labelStyle(.titleAndIcon)
                    .font(Saku.body(13, .heavy)).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(Capsule().fill(Saku.teal.opacity(hovering ? 0.75 : 0.45)))
            }
            .padding(28)
            .frame(width: 330, height: 360)
            .glass(cornerRadius: 34, tint: hovering ? Saku.teal : nil)
            .scaleEffect(hovering ? 1.03 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hovering)
            .contentShape(RoundedRectangle(cornerRadius: 34))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open \(title)")
    }
}

/// Sidebar button back to the home page.
struct HomeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Home", systemImage: "chevron.left")
                .font(Saku.body(12, .heavy)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .glass(cornerRadius: 12, shadow: false)
        }
        .buttonStyle(.plain)
        .help("Back to the home page")
    }
}

/// The Cursors card's own logo: a big glossy arrow cursor clicking, with sparkles.
struct CursorLogo: View {
    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                LogoTile(side: side, colors: [Saku.pink, Saku.teal, Saku.tealDeep])

                // Click ripple under the arrow's tip
                ForEach(0..<2) { i in
                    Circle()
                        .strokeBorder(.white.opacity(0.55 - Double(i) * 0.25), lineWidth: 3)
                        .frame(width: side * (0.2 + CGFloat(i) * 0.16), height: side * (0.2 + CGFloat(i) * 0.16))
                        .position(x: side * 0.36, y: side * 0.3)
                }

                // Arrow
                ArrowShape()
                    .fill(.white)
                    .overlay(ArrowShape().stroke(Saku.night, style: StrokeStyle(lineWidth: side * 0.035, lineJoin: .round)))
                    .frame(width: side * 0.4, height: side * 0.6)
                    .shadow(color: .black.opacity(0.35), radius: 4, x: 2, y: 4)
                    .position(x: side * 0.36 + side * 0.2, y: side * 0.3 + side * 0.3)

                // Sparkles
                Image(systemName: "sparkle").font(.system(size: side * 0.16, weight: .black)).foregroundStyle(.white)
                    .position(x: side * 0.78, y: side * 0.24)
                Image(systemName: "sparkle").font(.system(size: side * 0.09, weight: .black)).foregroundStyle(.white.opacity(0.85))
                    .position(x: side * 0.2, y: side * 0.76)
            }
            .frame(width: side, height: side)
        }
        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
    }
}

/// The classic arrow pointer, tip at the top-left corner of its frame.
struct ArrowShape: Shape {
    func path(in r: CGRect) -> Path {
        // Points on a 12 × 18 grid.
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 15.5), (3.8, 12), (6.6, 17.8), (9.2, 16.6), (6.5, 10.9), (11.6, 10.9)]
        var p = Path()
        for (i, pt) in pts.enumerated() {
            let point = CGPoint(x: r.minX + pt.0 / 12 * r.width, y: r.minY + pt.1 / 18 * r.height)
            if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
        }
        p.closeSubpath()
        return p
    }
}

/// The glossy rounded tile behind the home page logos.
struct LogoTile: View {
    let side: CGFloat
    let colors: [Color]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .center))
            shape.strokeBorder(.white.opacity(0.8), lineWidth: 2.5)
        }
    }
}

/// The Wallpapers card's logo, matching `CursorLogo`: a little desktop with a
/// landscape picture, a play badge and sparkles.
struct WallpaperLogo: View {
    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let screen = CGRect(x: side * 0.17, y: side * 0.22, width: side * 0.66, height: side * 0.44)
            let outline = Saku.night
            ZStack {
                LogoTile(side: side, colors: [Saku.teal, Saku.tealDeep, Saku.pink])

                // Stand
                Path { p in
                    p.move(to: CGPoint(x: side * 0.44, y: screen.maxY))
                    p.addLine(to: CGPoint(x: side * 0.41, y: side * 0.76))
                    p.addLine(to: CGPoint(x: side * 0.59, y: side * 0.76))
                    p.addLine(to: CGPoint(x: side * 0.56, y: screen.maxY))
                    p.closeSubpath()
                }
                .fill(.white)
                .overlay(Path { p in
                    p.move(to: CGPoint(x: side * 0.35, y: side * 0.77))
                    p.addLine(to: CGPoint(x: side * 0.65, y: side * 0.77))
                }.stroke(outline, style: StrokeStyle(lineWidth: side * 0.035, lineCap: .round)))

                // Screen with a picture: sky, sun, two hills
                ZStack {
                    LinearGradient(colors: [Color(hex: 0x8FD3FF), Color(hex: 0xFFD1E8)], startPoint: .top, endPoint: .bottom)
                    Circle().fill(Color(hex: 0xFFE36E))
                        .frame(width: side * 0.13, height: side * 0.13)
                        .position(x: screen.width * 0.72, y: screen.height * 0.3)
                    Path { p in
                        let w = screen.width, h = screen.height
                        p.move(to: CGPoint(x: 0, y: h))
                        p.addLine(to: CGPoint(x: 0, y: h * 0.72))
                        p.addQuadCurve(to: CGPoint(x: w * 0.55, y: h * 0.78), control: CGPoint(x: w * 0.25, y: h * 0.25))
                        p.addQuadCurve(to: CGPoint(x: w, y: h * 0.6), control: CGPoint(x: w * 0.8, y: h * 0.4))
                        p.addLine(to: CGPoint(x: w, y: h))
                        p.closeSubpath()
                    }
                    .fill(Color(hex: 0x5BC48A))
                }
                .frame(width: screen.width, height: screen.height)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.06, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: side * 0.06, style: .continuous)
                    .stroke(outline, lineWidth: side * 0.035))
                .overlay(RoundedRectangle(cornerRadius: side * 0.06 + side * 0.03, style: .continuous)
                    .stroke(.white, lineWidth: side * 0.03).padding(-side * 0.032))
                .shadow(color: .black.opacity(0.3), radius: 4, x: 2, y: 4)
                .position(x: screen.midX, y: screen.midY)

                // Play badge
                ZStack {
                    Circle().fill(.white)
                    Circle().strokeBorder(outline, lineWidth: side * 0.03)
                    Image(systemName: "play.fill").font(.system(size: side * 0.1, weight: .black))
                        .foregroundStyle(Saku.tealDeep).offset(x: side * 0.008)
                }
                .frame(width: side * 0.24, height: side * 0.24)
                .shadow(color: .black.opacity(0.3), radius: 3, x: 1, y: 3)
                .position(x: screen.maxX - side * 0.02, y: screen.maxY - side * 0.02)

                // Sparkles
                Image(systemName: "sparkle").font(.system(size: side * 0.12, weight: .black)).foregroundStyle(.white)
                    .position(x: side * 0.15, y: side * 0.15)
                Image(systemName: "sparkle").font(.system(size: side * 0.08, weight: .black)).foregroundStyle(.white.opacity(0.85))
                    .position(x: side * 0.86, y: side * 0.13)
            }
            .frame(width: side, height: side)
        }
        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
    }
}
