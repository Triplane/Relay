import SwiftUI

struct PlaceholderImage: View {
    let name: String
    let usesSystemIcon: Bool
    let width: CGFloat

    init(_ name: String, usesSystemIcon: Bool = false, width: CGFloat) {
        self.name = name
        self.usesSystemIcon = usesSystemIcon
        self.width = width
    }

    var body: some View {
        fittedImage
            .foregroundStyle(.tertiary)
    }

    private var image: Image {
        let image = usesSystemIcon ? Image(systemName: name) : Image(name)
        return image.renderingMode(.template)
    }

    private var fittedImage: some View {
        image
            .interpolation(.high)
            .resizable()
            .symbolRenderingMode(.monochrome)
            .aspectRatio(contentMode: .fit)
            .frame(width: width)
    }
}
