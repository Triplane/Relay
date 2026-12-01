import SwiftUI

/// What a request's badge shows: its method, or for a connection its protocol.
nonisolated enum RequestBadge: Hashable, Sendable {
    case method(HTTPMethod)
    case webSocket
    /// A connection type written by a newer Relay.
    case connection

    init(_ request: HTTPRequestModel) {
        switch request.kind {
        case .http: self = .method(request.method)
        case .webSocket: self = .webSocket
        case .unsupported: self = .connection
        }
    }

    var label: String {
        switch self {
        case .method(let method): method.rawValue
        case .webSocket: "WSS"
        case .connection: "CONN"
        }
    }

    var shortLabel: String {
        switch self {
        case .method(let method): method.shortLabel
        case .webSocket: "WSS"
        case .connection: "CONN"
        }
    }

    var nsColor: NSColor {
        switch self {
        case .method(let method): method.nsColor
        case .webSocket: .systemIndigo
        case .connection: .systemGray
        }
    }

    /// The badge's tooltip, for a label that may be abbreviated or isn't self-explanatory.
    var help: String {
        switch self {
        case .method(let method): method.isStandard ? "" : method.rawValue
        case .webSocket: "WebSocket"
        case .connection: "A connection type this version of Relay doesn't support"
        }
    }
}

struct MethodBadge: View {
    let badge: RequestBadge
    var compact: Bool = false
    var isSelected: Bool = false
    /// The badge's color on a selection, which is drawn in the accent color.
    var selectedColor: NSColor = .alternateSelectedControlTextColor

    @Environment(\.appearsActive) private var appearsActive

    init(method: HTTPMethod, compact: Bool = false, isSelected: Bool = false, selectedColor: NSColor = .alternateSelectedControlTextColor) {
        self.init(badge: .method(method), compact: compact, isSelected: isSelected, selectedColor: selectedColor)
    }

    init(badge: RequestBadge, compact: Bool = false, isSelected: Bool = false, selectedColor: NSColor = .alternateSelectedControlTextColor) {
        self.badge = badge
        self.compact = compact
        self.isSelected = isSelected
        self.selectedColor = selectedColor
    }

    private var badgeColor: Color {
        if isSelected {
            return Color(nsColor: selectedColor).opacity(0.75)
        }
        return Color(nsColor: methodColor)
    }

    private var textColor: Color {
        isSelected ? badgeColor : Color(nsColor: methodColor.badgeForeground)
    }

    /// Like other window chrome, the method colours drop out while the window is inactive.
    private var methodColor: NSColor {
        appearsActive ? badge.nsColor : .systemGray
    }

    private var label: String {
        compact ? badge.shortLabel : badge.label
    }

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .truncationMode(.tail)
            .foregroundStyle(textColor)
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
            .frame(width: compact ? 32 : 50, alignment: .center)
            .background(badgeColor.opacity(0.1))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(badgeColor.opacity(0.3), lineWidth: 3)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
            // Custom methods can be abbreviated or scaled down to fit, so show the full name.
            .help(badge.help)
    }
}
