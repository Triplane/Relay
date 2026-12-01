import AppKit
import SwiftUI

/// The rows of a message transcript: time, direction (only when the transcript has sent
/// messages), event name, id, a one-line data preview and size. An `NSTableView`, since streams
/// reach thousands of rows; appended rows are inserted rather than reloaded, and Follow keeps the
/// newest row in view until the user scrolls up.
struct TranscriptTableView: NSViewRepresentable {
    let messages: [TranscriptMessage]
    /// The filter `messages` went through; a change reloads every row.
    let filter: TranscriptFilter
    let showsDirection: Bool
    /// A connection's messages: a Kind column instead of SSE's Event and ID.
    var isConnection = false
    @Binding var selection: UUID?
    @Binding var isFollowing: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = StripedTableView()
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.rowHeight = 20
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.allowsMultipleSelection = false
        tableView.allowsColumnReordering = false
        tableView.setAccessibilityIdentifier("response-events-table")

        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = column.minWidth
            tableColumn.resizingMask = column == .data ? .autoresizingMask : .userResizingMask
            tableView.addTableColumn(tableColumn)
        }

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        context.coordinator.attach(tableView: tableView, scrollView: scrollView)
        context.coordinator.update(from: self)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(from: self)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    enum Column: String, CaseIterable {
        case time, direction, event, id, data, size

        var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("transcript.\(rawValue)") }

        var title: String {
            switch self {
            case .time: "Time"
            case .direction: ""
            case .event: "Event"
            case .id: "ID"
            case .data: "Data"
            case .size: "Size"
            }
        }

        var width: CGFloat {
            switch self {
            case .time: 74
            case .direction: 16
            case .event: 96
            case .id: 56
            case .data: 300
            case .size: 60
            }
        }

        var minWidth: CGFloat {
            switch self {
            case .direction: 16
            case .data: 80
            default: 36
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private weak var tableView: NSTableView?
        private weak var scrollView: NSScrollView?
        private var rows: [TranscriptMessage] = []
        private var appliedFilter: TranscriptFilter?
        private var selection: Binding<UUID?>?
        private var isFollowing: Binding<Bool>?
        private var wasFollowing = true
        /// Set while the coordinator scrolls or reloads, so those don't read as the user scrolling.
        private var isUpdating = false
        private var boundsObserver: NSObjectProtocol?

        private static let previewLength = 400
        private static let sizeFormatter: ByteCountFormatter = {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .binary
            formatter.allowsNonnumericFormatting = false
            return formatter
        }()

        func attach(tableView: NSTableView, scrollView: NSScrollView) {
            self.tableView = tableView
            self.scrollView = scrollView
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.userDidScroll() }
            }
        }

        func detach() {
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            boundsObserver = nil
        }

        func update(from view: TranscriptTableView) {
            selection = view.$selection
            isFollowing = view.$isFollowing
            guard let tableView else { return }

            tableView.tableColumn(withIdentifier: Column.direction.identifier)?.isHidden = !view.showsDirection
            tableView.tableColumn(withIdentifier: Column.id.identifier)?.isHidden = view.isConnection
            tableView.tableColumn(withIdentifier: Column.event.identifier)?.title = view.isConnection ? "Kind" : Column.event.title
            tableView.setAccessibilityIdentifier(view.isConnection ? "response-messages-table" : "response-events-table")

            isUpdating = true
            defer { isUpdating = false }

            let old = rows
            let new = view.messages
            let filterChanged = view.filter != appliedFilter
            appliedFilter = view.filter
            // Messages never change once added, so the ends and the count tell what happened.
            if filterChanged || !Self.isSame(old: old, new: new) {
                rows = new
                if !filterChanged, Self.isAppend(old: old, new: new) {
                    tableView.insertRows(at: IndexSet(old.count..<new.count), withAnimation: [])
                } else {
                    tableView.reloadData()
                }
            }

            syncSelection(view.selection)

            let startedFollowing = view.isFollowing && !wasFollowing
            wasFollowing = view.isFollowing
            if view.isFollowing, !rows.isEmpty, startedFollowing || old.count != rows.count || old.last?.id != rows.last?.id {
                tableView.scrollRowToVisible(rows.count - 1)
            }
        }

        private static func isSame(old: [TranscriptMessage], new: [TranscriptMessage]) -> Bool {
            old.count == new.count && old.first?.id == new.first?.id && old.last?.id == new.last?.id
        }

        /// Whether `new` is `old` with messages added at the end.
        private static func isAppend(old: [TranscriptMessage], new: [TranscriptMessage]) -> Bool {
            guard !old.isEmpty, new.count > old.count else { return false }
            return new[0].id == old[0].id && new[old.count - 1].id == old[old.count - 1].id
        }

        private func syncSelection(_ id: UUID?) {
            guard let tableView else { return }
            let row = id.flatMap { id in rows.firstIndex { $0.id == id } } ?? -1
            guard row != tableView.selectedRow else { return }
            if row >= 0 {
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                tableView.deselectAll(nil)
            }
        }

        /// Pauses Follow when the user scrolls up, and resumes it when they scroll back to the end.
        private func userDidScroll() {
            guard !isUpdating, let scrollView, let documentView = scrollView.documentView, let isFollowing else { return }
            let visible = scrollView.contentView.bounds
            let atBottom = visible.maxY >= documentView.frame.height - 4
            if atBottom != isFollowing.wrappedValue {
                // Not during a view update: SwiftUI may be mid-update when bounds change.
                DispatchQueue.main.async {
                    self.wasFollowing = atBottom
                    isFollowing.wrappedValue = atBottom
                }
            }
        }

        // MARK: Data source and delegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let tableView else { return }
            let row = tableView.selectedRow
            let id = row >= 0 && row < rows.count ? rows[row].id : nil
            if selection?.wrappedValue != id {
                selection?.wrappedValue = id
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue.replacingOccurrences(of: "transcript.", with: "")),
                  row < rows.count else { return nil }
            let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? TranscriptCellView
                ?? TranscriptCellView(identifier: tableColumn.identifier, alignment: column == .size || column == .time ? .right : .left)
            configure(cell, column: column, message: rows[row])
            return cell
        }

        private func configure(_ cell: TranscriptCellView, column: Column, message: TranscriptMessage) {
            let field = cell.label
            field.font = .systemFont(ofSize: 11)
            field.textColor = .labelColor
            switch column {
            case .time:
                field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                field.textColor = .secondaryLabelColor
                field.stringValue = message.formattedOffset
            case .direction:
                switch message.direction {
                case .sent:
                    field.stringValue = "↑"
                    field.textColor = .systemBlue
                case .received:
                    field.stringValue = "↓"
                    field.textColor = .systemGreen
                case .system:
                    field.stringValue = "●"
                    field.textColor = .tertiaryLabelColor
                }
            case .event:
                switch message.kind {
                case .event:
                    field.stringValue = message.eventName ?? "message"
                    field.font = .systemFont(ofSize: 11, weight: .medium)
                case .error:
                    field.stringValue = "error"
                    field.textColor = .systemRed
                case .comment, .notice:
                    field.stringValue = message.kind.rawValue
                    field.textColor = .secondaryLabelColor
                default:
                    field.stringValue = message.kind.rawValue
                }
            case .id:
                field.stringValue = message.attribute(ServerSentEventParser.Field.id) ?? ""
                field.textColor = .secondaryLabelColor
            case .data:
                field.stringValue = Self.preview(of: message)
                field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                switch message.kind {
                case .comment, .notice: field.textColor = .secondaryLabelColor
                case .error: field.textColor = .systemRed
                default: break
                }
            case .size:
                field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                field.textColor = .secondaryLabelColor
                field.stringValue = Self.sizeFormatter.string(fromByteCount: Int64(message.byteCount))
            }
        }

        private static func preview(of message: TranscriptMessage) -> String {
            switch message.kind {
            case .binary:
                return message.payloadData.map(binaryPreview) ?? ""
            case .pong:
                return message.attribute(ConnectionSession.Attribute.roundTrip).map { "\($0) ms" } ?? ""
            case .close:
                let details = [
                    message.attribute(ConnectionSession.Attribute.code).map { "code \($0)" },
                    message.attribute(ConnectionSession.Attribute.reason),
                ].compactMap { $0 }
                return ([message.text ?? ""] + details).filter { !$0.isEmpty }.joined(separator: " · ")
            default:
                break
            }
            if let text = message.text {
                let prefix = text.prefix(previewLength)
                return String(prefix).replacingOccurrences(of: "\n", with: " ⏎ ")
            }
            if let data = message.data {
                return binaryPreview(data)
            }
            return ""
        }

        /// The first bytes as hex, after the count.
        private static func binaryPreview(_ data: Data) -> String {
            let bytes = data.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " ")
            let count = data.count == 1 ? "1 byte" : "\(data.count.formatted()) bytes"
            return data.isEmpty ? count : "\(count): \(bytes)\(data.count > 24 ? " …" : "")"
        }
    }
}

/// A table striped like Relay's SwiftUI lists (a faint wash on odd rows, down past the last row)
/// rather than with AppKit's alternating colours, whose dark-mode stripe is near black.
private final class StripedTableView: NSTableView {
    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        let stride = rowHeight + intercellSpacing.height
        guard stride > 0 else { return }
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        var row = max(0, Int(clipRect.minY / stride))
        while CGFloat(row) * stride < clipRect.maxY {
            if !row.isMultiple(of: 2) {
                NSRect(x: clipRect.minX, y: CGFloat(row) * stride, width: clipRect.width, height: stride).fill(using: .sourceOver)
            }
            row += 1
        }
    }
}

/// A single-line, truncating text cell.
private final class TranscriptCellView: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.alignment = alignment
        label.cell?.truncatesLastVisibleLine = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
