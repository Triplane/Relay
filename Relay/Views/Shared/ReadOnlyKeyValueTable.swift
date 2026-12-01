import SwiftUI

/// A read-only, selectable two-column table of key/value rows, used inside a `DisclosureCard`.
struct ReadOnlyKeyValueTable: View {
    let pairs: [KeyValuePair]
    var keyTitle: String = "Key"
    var valueTitle: String = "Value"
    let emptyMessage: String

    @Environment(\.theme) private var theme

    var body: some View {
        if pairs.isEmpty {
            Text(emptyMessage)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 24)
                .padding(.bottom, 16)
        } else {
            VStack(spacing: 0) {
                // Column header row
                HStack(spacing: 0) {
                    Text(keyTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                        .frame(width: 1, height: 16)
                        .padding(.horizontal, 24)
                    Text(valueTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .cardHeaderBackground()

                Divider()

                LazyVStack(spacing: 0) {
                    Spacer().frame(height: 4)
                    ForEach(Array(pairs.enumerated()), id: \.element.id) { item in
                        let index = item.offset
                        let pair = item.element
                        HStack(spacing: 8) {
                            Text(pair.key)
                                .font(.system(size: 13, weight: .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                            Text(pair.value)
                                .font(.system(size: 13, weight: .regular, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(index.isMultiple(of: 2) ? Color.clear : theme.cardStripe)
                        )
                        .padding(.horizontal, 8)
                    }
                }
            }
        }
    }
}
