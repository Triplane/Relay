import Foundation

/// Describes what item to open when a new window is created via "Open in New Window".
enum NewWindowRequest {
    case request(UUID)
    case draft(UUID)
    case history(UUID)
}

/// What a main window that's about to open should show: the workspace of the window it was opened
/// from (New Window, New Tab, Open in New Window), and optionally an item to select.
struct PendingNewWindow {
    var workspaceId: UUID?
    var item: NewWindowRequest?
}
