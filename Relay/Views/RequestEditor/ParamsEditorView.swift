import SwiftUI

struct ParamsEditorView: View {
    @Binding var params: [KeyValuePair]

    var body: some View {
        KeyValueEditorView(
            pairs: $params,
            keyPlaceholder: "Parameter",
            valuePlaceholder: "Value",
            itemName: "Parameter"
        )
    }
}
