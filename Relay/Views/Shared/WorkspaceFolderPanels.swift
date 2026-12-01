import AppKit

/// The panels for workspace folders: opening one, importing a copy of one or of a collection in
/// one, naming one to move a workspace to or create one in, and finding one that moved.
enum WorkspaceFolderPanels {
    /// File → Open Workspace…: a folder with a `relay-workspace.json`, such as a teammate's clone.
    static func chooseWorkspaceToOpen() -> URL? {
        let panel = folderPanel()
        panel.title = "Open Workspace"
        panel.message = "Choose a workspace folder, such as one cloned from a teammate's repository."
        panel.prompt = "Open"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// File → Import → Relay Workspace…: a workspace folder to copy into Relay.
    static func chooseWorkspaceToImport() -> URL? {
        let panel = folderPanel()
        panel.title = "Import Relay Workspace"
        panel.message = "Choose a workspace folder to copy into Relay."
        panel.prompt = "Import"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// File → Import → Relay Collection…: a collection's folder, such as one under a workspace
    /// folder's `collections/`, to copy into this workspace.
    static func chooseCollectionToImport() -> URL? {
        let panel = folderPanel()
        panel.title = "Import Relay Collection"
        panel.message = "Choose a collection's folder to copy into this workspace."
        panel.prompt = "Import"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Move to Folder…: a save panel naming the new folder to create, defaulting to the workspace's
    /// name. Choosing an existing name asks to replace it, but Relay never deletes anything: an
    /// empty folder is used as it is, and one with files in it keeps the panel open.
    static func chooseFolderForMove(workspaceName: String) -> URL? {
        chooseNewFolder(title: "Move \(workspaceName) to Folder", folderName: workspaceName, prompt: "Move")
    }

    /// New Workspace's folder: a save panel naming the folder to create the workspace in, with the
    /// same rules as Move to Folder….
    static func chooseFolderForNewWorkspace(workspaceName: String) -> URL? {
        chooseNewFolder(title: "Choose Workspace Folder", folderName: workspaceName, prompt: "Choose")
    }

    private static func chooseNewFolder(title: String, folderName: String, prompt: String) -> URL? {
        let panel = NSSavePanel()
        let validator = NewFolderValidator()
        panel.delegate = validator
        panel.canCreateDirectories = true
        panel.showsTagField = false
        panel.title = title
        panel.nameFieldLabel = "Folder Name:"
        panel.nameFieldStringValue = folderName.replacingOccurrences(of: "/", with: "-")
        panel.prompt = prompt
        let response = panel.runModal()
        panel.delegate = nil
        return response == .OK ? panel.url : nil
    }

    /// Locate…: where a folder workspace is now.
    static func chooseFolderToLocate(workspaceName: String) -> URL? {
        let panel = folderPanel()
        panel.title = "Locate \(workspaceName)"
        panel.message = "Choose the folder that holds \(workspaceName)."
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func folderPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        return panel
    }

    /// Whether a dropped URL is a collection's folder: a folder with `collection.json` at the top.
    static func isCollectionFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent(WorkspaceFileLayout.collectionFile).path)
    }

    /// Whether a dropped URL is a workspace folder rather than a file to import.
    static func isWorkspaceFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent(WorkspaceFileLayout.workspaceFile).path)
    }
}

/// Refuses a Move to Folder… or New Workspace folder name already taken by a file, or by a folder
/// with anything but hidden files in it, which `WorkspaceFolderStore.relocate` would refuse too.
private final class NewFolderValidator: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, validate url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }
        let contents = isDirectory.boolValue ? (try? FileManager.default.contentsOfDirectory(atPath: url.path)) : nil
        if let contents, contents.allSatisfy({ $0.hasPrefix(".") }) { return }
        throw CocoaError(.fileWriteFileExists, userInfo: [
            NSLocalizedDescriptionKey: "“\(url.lastPathComponent)” already exists. Choose another name."
        ])
    }
}
