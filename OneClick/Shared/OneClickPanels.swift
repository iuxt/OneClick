import SwiftUI

struct OneClickPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content()
            .background(.background, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(.secondary.opacity(0.18))
                    .allowsHitTesting(false)
            }
    }
}

struct OneClickHeaderIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 42

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: size / 4))
            .accessibilityHidden(true)
    }
}
