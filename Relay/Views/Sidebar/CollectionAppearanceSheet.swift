import SwiftUI

/// Edits a collection's name, color and icon from the sidebar's Edit Appearance… item.
struct CollectionAppearanceSheet: View {
    let collection: Collection
    let save: (_ name: String, _ colorName: String?, _ iconName: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var colorName: String?
    @State private var iconName: String?

    init(collection: Collection, save: @escaping (_ name: String, _ colorName: String?, _ iconName: String?) -> Void) {
        self.collection = collection
        self.save = save
        _name = State(initialValue: collection.name)
        _colorName = State(initialValue: collection.colorName)
        _iconName = State(initialValue: collection.iconName)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.background)
                        .padding(4)
                        .background(.secondary)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                Text("Edit Appearance")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            Divider()

            HStack(spacing: 8) {
                Image(systemName: collectionIconSystemName(for: iconName))
                    .foregroundStyle(collectionIconColor(for: colorName) ?? .primary)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 24, height: 24)

                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commit)
            }
            .padding(.horizontal, 18)
            .padding(.top, 2)

            CollectionAppearancePicker(
                selectedColorName: $colorName,
                selectedIconName: $iconName
            )
            .padding(.vertical, 4)

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.beveled)
                Spacer()
                Button("Save", action: commit)
                    .buttonStyle(.beveledProminent)
                    .disabled(trimmedName.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(width: 340)
    }

    private func commit() {
        guard !trimmedName.isEmpty else { return }
        save(trimmedName, colorName, iconName)
        dismiss()
    }
}
