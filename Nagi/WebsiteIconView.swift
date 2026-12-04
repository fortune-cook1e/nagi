import SwiftUI

struct WebsiteIconView: View {
    let title: String
    let data: Data?
    let size: CGFloat

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().padding(size * 0.1)
            } else {
                Text(String(title.prefix(1)).uppercased())
                    .font(size > 40 ? .title2.weight(.medium) : .headline)
                    .foregroundStyle(NagiStyle.primaryText)
            }
        }
        .frame(width: size, height: size)
        .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(NagiStyle.hairline, lineWidth: 1))
        .accessibilityHidden(true)
    }
}
