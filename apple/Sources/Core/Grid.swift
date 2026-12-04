import SwiftUI

/// The layout grid of the app (HP 2026-12-03): every screen is laid out on it and checked against it.
/// Reference device: iPhone 14 Pro, 393 × 852 pt at @3x (1179 × 2556 px).
enum Grid {
    // the device
    static let screen = CGSize(width: 393, height: 852)
    static let scale: CGFloat = 3
    static let safeTop: CGFloat = 59          // status bar + Dynamic Island
    static let safeBottom: CGFloat = 34       // home indicator
    static let cornerRadius: CGFloat = 55     // the screen's own rounded corners
    /// the Dynamic Island (the Face ID sensors and the front camera): 126 × 37 pt, 11 pt from the top, centred
    static let island = CGRect(x: (393 - 126) / 2, y: 11, width: 126, height: 37)
    /// the home indicator bar: 134 × 5 pt, 8 pt above the bottom
    static let homeIndicator = CGRect(x: (393 - 134) / 2, y: 852 - 13, width: 134, height: 5)

    // the layout
    static let unit: CGFloat = 8              // everything sits on an 8 pt grid (4 pt for fine steps)
    static let margin: CGFloat = 16           // page margin left and right: nothing touches the screen edge
    static let gutter: CGFloat = 8            // space between columns
    static let columns = 4                    // 4 columns of 82.25 pt between the margins
    static let touch: CGFloat = 44            // smallest touch target (Apple HIG)
    static let thumbZone: CGFloat = 852 * 0.4 // the lower 40 % of the screen: where the thumb reaches easily

    static var columnWidth: CGFloat { (screen.width - 2 * margin - CGFloat(columns - 1) * gutter) / CGFloat(columns) }

    // sizes used across the pages, all on the grid
    static let posterWidth: CGFloat = 112     // posters in the scrolling rows (14 units)
    static let posterRatio: CGFloat = 1.5     // 2:3 posters
    static let rowSpacing: CGFloat = 24       // between the rows of a page
    static let cardRadius: CGFloat = 12
}

/// The grid drawn over the app (REELHOUSE_GRID=1, used by the simulator test for the pictures sent to HP): the safe
/// areas, the Dynamic Island, the screen corners, the home indicator, the margins, the columns, the 8 pt lines and
/// the thumb zone.
struct GridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let sx = w / Grid.screen.width, sy = h / Grid.screen.height
            Canvas { ctx, size in
                // 8 pt lines
                var lines = Path()
                var y: CGFloat = 0
                while y < size.height { lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: size.width, y: y)); y += Grid.unit * sy }
                ctx.stroke(lines, with: .color(.cyan.opacity(0.10)), lineWidth: 0.5)
                // safe areas
                ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: Grid.safeTop * sy)), with: .color(.red.opacity(0.16)))
                ctx.fill(Path(CGRect(x: 0, y: size.height - Grid.safeBottom * sy, width: size.width, height: Grid.safeBottom * sy)), with: .color(.red.opacity(0.16)))
                // thumb zone
                ctx.fill(Path(CGRect(x: 0, y: size.height - Grid.thumbZone * sy, width: size.width, height: Grid.thumbZone * sy - Grid.safeBottom * sy)), with: .color(.green.opacity(0.05)))
                // columns
                for c in 0..<Grid.columns {
                    let x = (Grid.margin + CGFloat(c) * (Grid.columnWidth + Grid.gutter)) * sx
                    ctx.fill(Path(CGRect(x: x, y: 0, width: Grid.columnWidth * sx, height: size.height)), with: .color(.blue.opacity(0.06)))
                }
                // margins
                var m = Path()
                m.move(to: CGPoint(x: Grid.margin * sx, y: 0)); m.addLine(to: CGPoint(x: Grid.margin * sx, y: size.height))
                m.move(to: CGPoint(x: size.width - Grid.margin * sx, y: 0)); m.addLine(to: CGPoint(x: size.width - Grid.margin * sx, y: size.height))
                ctx.stroke(m, with: .color(Color(red: 1, green: 0, blue: 1).opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                // Dynamic Island and home indicator
                let isl = CGRect(x: Grid.island.minX * sx, y: Grid.island.minY * sy, width: Grid.island.width * sx, height: Grid.island.height * sy)
                ctx.stroke(Path(roundedRect: isl, cornerRadius: isl.height / 2), with: .color(.orange), lineWidth: 1.5)
                let hi = CGRect(x: Grid.homeIndicator.minX * sx, y: Grid.homeIndicator.minY * sy, width: Grid.homeIndicator.width * sx, height: Grid.homeIndicator.height * sy)
                ctx.stroke(Path(roundedRect: hi, cornerRadius: hi.height / 2), with: .color(.orange), lineWidth: 1.5)
                // screen corners
                ctx.stroke(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: Grid.cornerRadius * sx), with: .color(.yellow.opacity(0.9)), lineWidth: 1.5)
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Page content between the grid's margins.
    func pageMargins() -> some View { padding(.horizontal, Grid.margin) }
}
