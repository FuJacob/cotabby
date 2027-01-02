import SwiftUI

/// File overview:
/// The small Cotabby affordance shown just outside a supported text field. It is the logo in miniature:
/// the cat on a royal ink chip, in the same colors over any app and in light and dark mode.
struct FieldEdgeIconIndicatorView: View {
    // Sized at 0.7 of the original chip so the affordance sits more discreetly beside the input.
    private let side: CGFloat = 14
    private let cornerRadius: CGFloat = 3.5

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(DesignColor.logoInk)
            Image("MenuBarCatIcon")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(height: 9.1)
                .foregroundStyle(DesignColor.logoCat)
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .fixedSize()
    }
}
