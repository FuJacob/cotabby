import SwiftUI

/// File overview:
/// Cotabby's cat redrawn for small sizes. The full logo has fur, paws and a smile that turn to noise
/// below about 30 points, so this keeps only what still reads there: the cursor, two ears, a tilted
/// head, and closed eyes.
struct CatMark: View {
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(DesignColor.brand)
            .frame(width: size, height: size)
            .overlay {
                ZStack {
                    CatMarkShape().fill(.white)
                    CatMarkFace()
                        .stroke(DesignColor.brand, style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round))
                }
                .padding(size * 0.13)
            }
            .accessibilityHidden(true)
    }
}

/// The silhouette, in a unit square: a cursor on the left and the cat leaning out from behind it.
struct CatMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(
            in: CGRect(x: 0.04, y: 0.02, width: 0.11, height: 0.96), cornerSize: CGSize(width: 0.055, height: 0.055)
        )
        // Ears first, tucked into the head so no seam shows.
        path.addPath(Self.ear(tip: CGPoint(x: 0.36, y: 0.02), left: CGPoint(x: 0.24, y: 0.44), right: CGPoint(x: 0.60, y: 0.22)))
        path.addPath(Self.ear(tip: CGPoint(x: 0.99, y: 0.20), left: CGPoint(x: 0.66, y: 0.24), right: CGPoint(x: 0.94, y: 0.56)))
        path.addEllipse(in: CGRect(x: 0.23, y: 0.17, width: 0.73, height: 0.62))
        // The body, showing below the head and cut off by the cursor's side. Drawn clockwise like the
        // head: shapes wound in opposite directions cancel out where they overlap.
        path.move(to: CGPoint(x: 0.23, y: 0.60))
        path.addLine(to: CGPoint(x: 0.76, y: 0.66))
        path.addCurve(
            to: CGPoint(x: 0.23, y: 0.95),
            control1: CGPoint(x: 0.74, y: 0.90), control2: CGPoint(x: 0.52, y: 1.02)
        )
        path.closeSubpath()
        return path.applying(Self.fit(rect))
    }

    private static func ear(tip: CGPoint, left: CGPoint, right: CGPoint) -> Path {
        var path = Path()
        path.move(to: left)
        path.addLine(to: tip)
        path.addLine(to: right)
        path.closeSubpath()
        return path
    }

    static func fit(_ rect: CGRect) -> CGAffineTransform {
        CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width, y: rect.height)
    }
}

/// Two closed, smiling eyes on the head's tilt.
private struct CatMarkFace: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for eye in [CGPoint(x: 0.42, y: 0.45), CGPoint(x: 0.74, y: 0.52)] {
            path.move(to: CGPoint(x: eye.x - 0.07, y: eye.y + 0.02))
            path.addQuadCurve(
                to: CGPoint(x: eye.x + 0.07, y: eye.y + 0.05), control: CGPoint(x: eye.x + 0.01, y: eye.y - 0.08)
            )
        }
        return path.applying(CatMarkShape.fit(rect))
    }
}
