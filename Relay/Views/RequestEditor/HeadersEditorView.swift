import SwiftUI

struct HeadersEditorView: View {
    @Binding var headers: [KeyValuePair]

    var body: some View {
        KeyValueEditorView(
            pairs: $headers,
            keyPlaceholder: "Header",
            valuePlaceholder: "Value",
            itemName: "Header",
            keyCompletion: .commonRequestHeaders,
            valueCompletion: .commonHeaderValues
        )
    }
}
