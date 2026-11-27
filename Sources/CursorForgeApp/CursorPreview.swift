import CoreGraphics
import CursorCore
import SwiftUI

extension LoadedCursor {
    /// The individual animation frames, cut from the largest image strip.
    var frameImages: [CGImage] {
        guard let strip = images.max(by: { $0.width < $1.width }) else { return [] }
        let h = strip.height / max(frames, 1)
        return (0..<frames).compactMap {
            strip.cropping(to: CGRect(x: 0, y: $0 * h, width: strip.width, height: h))
        }
    }

    /// A human-friendly label for the first slot this artwork covers.
    var label: String { names.lazy.compactMap { CursorNames.friendly[$0] }.first ?? names[0] }
}

extension LoadedTheme {
    /// Cursors in a familiar order: arrow, text, hand, busy states, then the rest.
    var displayCursors: [LoadedCursor] {
        let order = ["Arrow", "Text", "Pointing Hand", "Link", "Busy", "Wait", "Help", "Crosshair",
                     "Not Allowed", "Move", "Resize Left/Right", "Resize Up/Down",
                     "Resize Diagonal ↖", "Resize Diagonal ↗"]
        return cursors.enumerated().sorted { a, b in
            let ia = order.firstIndex(of: a.element.label) ?? order.count
            let ib = order.firstIndex(of: b.element.label) ?? order.count
            return ia == ib ? a.offset < b.offset : ia < ib
        }.map(\.element)
    }
}

enum CursorNames {
    static let friendly: [String: String] = [
        "com.apple.coregraphics.Arrow": "Arrow",
        "com.apple.coregraphics.IBeam": "Text",
        "com.apple.coregraphics.Wait": "Wait",
        "com.apple.coregraphics.Move": "Move",
        "com.apple.coregraphics.Alias": "Alias",
        "com.apple.coregraphics.Copy": "Copy",
        "com.apple.cursor.2": "Link",
        "com.apple.cursor.3": "Not Allowed",
        "com.apple.cursor.4": "Busy",
        "com.apple.cursor.5": "Copy Drag",
        "com.apple.cursor.7": "Crosshair",
        "com.apple.cursor.11": "Closed Hand",
        "com.apple.cursor.12": "Open Hand",
        "com.apple.cursor.13": "Pointing Hand",
        "com.apple.cursor.17": "Resize Left/Right",
        "com.apple.cursor.19": "Resize Left/Right",
        "com.apple.cursor.21": "Resize Up/Down",
        "com.apple.cursor.23": "Resize Up/Down",
        "com.apple.cursor.29": "Resize Diagonal ↗",
        "com.apple.cursor.33": "Resize Diagonal ↖",
        "com.apple.cursor.39": "Move",
        "com.apple.cursor.40": "Help",
        "com.apple.cursor.42": "Zoom In",
        "com.apple.cursor.43": "Zoom Out",
    ]
}

/// Plays a cursor's animation at its own speed.
struct AnimatedCursor: View {
    let frames: [CGImage]
    let duration: Double
    var size: CGFloat = 48

    init(cursor: LoadedCursor, size: CGFloat = 48) {
        frames = cursor.frameImages
        duration = cursor.frameDuration
        self.size = size
    }

    var body: some View {
        if frames.count > 1 {
            TimelineView(.periodic(from: .now, by: max(duration, 0.016))) { context in
                let i = Int(context.date.timeIntervalSinceReferenceDate / duration) % frames.count
                frameView(frames[i])
            }
        } else if let first = frames.first {
            frameView(first)
        } else {
            Image(systemName: "questionmark.square.dashed").frame(width: size, height: size)
        }
    }

    private func frameView(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

/// A card in the theme detail grid. Hovering lifts it and turns the pointer
/// into this cursor (inside the window only).
struct CursorTile: View {
    let cursor: LoadedCursor
    let tint: Color
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 10) {
            // Inventory-slot look: cream slot, thick white rim, hard shadow.
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Saku.cream.opacity(hovering ? 0.95 : 0.82))
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(hovering ? Saku.teal : .white.opacity(0.7), lineWidth: hovering ? 2.5 : 1.5)
                AnimatedCursor(cursor: cursor, size: 66)
                if cursor.frames > 1 {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Saku.pink))
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .offset(x: 6, y: -6)
                }
            }
            .frame(width: 112, height: 112)
            .shadow(color: (hovering ? Saku.teal : .black).opacity(hovering ? 0.45 : 0.25),
                    radius: hovering ? 16 : 10, y: hovering ? 8 : 5)

            VStack(spacing: 2) {
                Text(cursor.label.uppercased())
                    .font(Saku.body(12, .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(cursor.frames > 1 ? "\(cursor.frames) frames" : "still")
                    .font(Saku.body(11, .semibold))
                    .foregroundStyle(cursor.frames > 1 ? Saku.teal : Saku.muted)
            }
        }
        .frame(width: 128)
        .offset(y: hovering ? -4 : 0)
        .scaleEffect(hovering ? 1.04 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hovering)
        .onHover { hovering = $0 }
        .tryOn(cursor)
        .help(cursor.names.joined(separator: "\n"))
    }
}
