import AppKit
import SwiftUI

/// The multipart body table. Laid out like `KeyValueEditorView`, with a Text/File menu at the
/// start of each value cell; file parts show their path and a Choose… button instead of a value.
struct MultipartEditorView: View {
    @Binding var parts: [MultipartPart]
    @Environment(\.undoRegistrar) private var undoRegistrar
    @Environment(\.isEnabled) private var isEnabled
    // The fields are NSViewRepresentables, which take no part in @FocusState, so a newly added
    // part asks for the caret in its name field through this one-shot request.
    @State private var pendingFocusPartID: UUID?

    private func bindingForPart(_ id: UUID) -> Binding<MultipartPart> {
        Binding(
            get: {
                parts.first(where: { $0.id == id }) ?? MultipartPart(id: id)
            },
            set: { newValue in
                if let idx = parts.firstIndex(where: { $0.id == id }) {
                    parts[idx] = newValue
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            KeyValueEditorHeader(keyTitle: "Part", valueTitle: "Value")

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { item in
                        let part = item.element
                        let partBinding = bindingForPart(part.id)
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { part.enabled },
                                set: { newValue in
                                    updatePart(part.id, actionName: newValue ? "Enable Part" : "Disable Part") {
                                        $0.enabled = newValue
                                    }
                                }
                            ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                .frame(width: 30)

                            InsetTextField(
                                "Part",
                                text: partBinding.name,
                                focusRequest: pendingFocusPartID == part.id,
                                onFocusRequestFulfilled: { pendingFocusPartID = nil }
                            )
                            .variableExpansionTooltip(for: part.name)

                            HStack(spacing: 4) {
                                typeMenu(for: part)

                                if part.isFile {
                                    // A typed path no longer matches the file chosen with Choose…,
                                    // so drop that file's bookmark and name.
                                    InsetTextField("File path", text: Binding(
                                        get: { part.value },
                                        set: { newValue in
                                            guard newValue != partBinding.wrappedValue.value else { return }
                                            partBinding.wrappedValue.value = newValue
                                            partBinding.wrappedValue.bookmark = nil
                                            partBinding.wrappedValue.fileName = nil
                                        }
                                    ))

                                    Button {
                                        chooseFile(for: part.id)
                                    } label: {
                                        Text("Choose…")
                                            .font(.system(size: 13, weight: .regular))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .frame(height: 30)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(SubtleIconButtonStyle())
                                    .fixedSize()
                                } else {
                                    InsetTextField("Value", text: partBinding.value)
                                        .variableExpansionTooltip(for: part.value)
                                }
                            }

                            KeyValueRemoveButton {
                                let oldParts = parts
                                parts.removeAll { $0.id == part.id }
                                let newParts = parts
                                undoRegistrar?.register("Remove Part", undo: {
                                    self.parts = oldParts
                                }, redo: {
                                    self.parts = newParts
                                })
                            }
                        }
                        .keyValueRowStyle(index: item.offset)
                    }

                    // Add row
                    if isEnabled {
                        KeyValueAddRowButton(title: "Add Part") {
                            let oldParts = parts
                            let newPart = MultipartPart()
                            parts.append(newPart)
                            let newParts = parts
                            undoRegistrar?.register("Add Part", undo: {
                                self.parts = oldParts
                            }, redo: {
                                self.parts = newParts
                            })
                            pendingFocusPartID = newPart.id
                        }
                    }
                }
            }
        }
    }

    private func typeMenu(for part: MultipartPart) -> some View {
        NSMenuButton(
            items: [
                OverflowMenuItem(title: "Text", systemImage: "textformat", isChecked: !part.isFile) {
                    setIsFile(false, for: part.id)
                },
                OverflowMenuItem(title: "File", systemImage: "doc", isChecked: part.isFile) {
                    setIsFile(true, for: part.id)
                },
            ],
            help: part.isFile ? "File part" : "Text part"
        ) {
            Image(systemName: part.isFile ? "doc" : "textformat")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
    }

    // MARK: - Mutations

    private func setIsFile(_ isFile: Bool, for id: UUID) {
        guard let part = parts.first(where: { $0.id == id }), part.isFile != isFile else { return }
        updatePart(id, actionName: "Change Part Type") { $0.isFile = isFile }
    }

    private func chooseFile(for id: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        updatePart(id, actionName: "Choose File") {
            $0.value = url.path
            $0.fileName = url.lastPathComponent
            $0.bookmark = MultipartPart.securityScopedBookmark(for: url)
        }
    }

    /// Applies `change` to one part as a single undo step.
    private func updatePart(_ id: UUID, actionName: String, _ change: (inout MultipartPart) -> Void) {
        guard let idx = parts.firstIndex(where: { $0.id == id }) else { return }
        let oldParts = parts
        change(&parts[idx])
        let newParts = parts
        undoRegistrar?.register(actionName, undo: {
            self.parts = oldParts
        }, redo: {
            self.parts = newParts
        })
    }
}
