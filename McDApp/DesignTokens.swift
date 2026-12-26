import SwiftUI
import UIKit

enum Design {
    static let brandYellow = Color(red: 1, green: 0.78, blue: 0)
    static let brandRed = Color.red
    static let card = Color(.secondarySystemGroupedBackground)
    static let pageBackground = Color(.systemGroupedBackground)
    static let cardRadius: CGFloat = 16
    static let smallRadius: CGFloat = 12
    static let buttonHeight: CGFloat = 48
}

extension View {
    func cardStyle() -> some View {
        background(Design.card)
            .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
            .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
    }
}
