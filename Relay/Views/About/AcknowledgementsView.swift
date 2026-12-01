import SwiftUI

/// The Acknowledgements window: everything Relay credits, with its license text.
struct AcknowledgementsView: View {
    var body: some View {
        if let library = AcknowledgementLibrary.bundled {
            AcknowledgementsBrowser(library: library)
        } else {
            ContentUnavailableView("Acknowledgements Aren't Available", systemImage: "doc.text")
        }
    }
}

private struct AcknowledgementsBrowser: View {
    let library: AcknowledgementLibrary

    @State private var selection: Acknowledgement.ID?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(library.sections) { section in
                    Section(section.title) {
                        ForEach(section.entries) { entry in
                            Text(entry.name)
                                .lineLimit(1)
                                .tag(entry.id)
                                .accessibilityIdentifier("acknowledgements-row-\(entry.name)")
                        }
                    }
                }
            }
            .accessibilityIdentifier("acknowledgements-sidebar")
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            if let entry = library.entry(id: selection) {
                AcknowledgementDetail(entry: entry)
            }
        }
        .navigationTitle("Acknowledgements")
        .onAppear {
            if selection == nil { selection = library.entries.first?.id }
        }
    }
}

private struct AcknowledgementDetail: View {
    let entry: Acknowledgement

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(.title2.weight(.semibold))
                    if !entry.subtitle.isEmpty {
                        Text(entry.subtitle)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                // Monospaced, because license files are wrapped by hand at about 80 columns.
                Text(entry.text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("acknowledgements-text")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        // A new entry starts at the top.
        .id(entry.id)
        .frame(minWidth: 580)
    }
}
