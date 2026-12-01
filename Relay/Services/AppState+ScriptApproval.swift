import Foundation

/// Script approval: which scripts may run on this Mac (`ScriptApprovals`). A level runs only while
/// its Enabled switch is on and its current source is approved; unapproved levels are skipped and
/// named in the run's report.
extension AppState {
    func isScriptApproved(_ scripts: ScriptSet, owner: ScriptOwner, phase: ScriptPhase) -> Bool {
        !scripts.hasRunnableScript(phase) || scriptApprovals.isApproved(scripts.source(for: phase), owner: owner, phase: phase)
    }

    /// The phases of a level with a script that hasn't been approved.
    func unapprovedPhases(of owner: ScriptOwner) -> [ScriptPhase] {
        guard let scripts = scripts(of: owner) else { return [] }
        return ScriptPhase.allCases.filter { !isScriptApproved(scripts, owner: owner, phase: $0) }
    }

    /// Allows a level's scripts as they are now, or just one phase's: the Scripts tab's Allow button.
    func approveScripts(of owner: ScriptOwner, phase only: ScriptPhase? = nil) {
        guard let scripts = scripts(of: owner) else { return }
        for phase in ScriptPhase.allCases where scripts.hasRunnableScript(phase) && (only == nil || only == phase) {
            scriptApprovals.approve(scripts.source(for: phase), owner: owner, phase: phase)
        }
        scheduleSave()
    }

    /// Forgets every approval, so every script waits for Allow again: the Developer menu's Reset
    /// Script Approvals.
    func resetScriptApprovals() {
        scriptApprovals.load([:])
        scheduleSave()
    }

    /// A script typed in Relay is approved as it's typed.
    func approveEditedScripts(_ scripts: ScriptSet, of owner: ScriptOwner) {
        var changed = false
        for phase in ScriptPhase.allCases where scripts.hasRunnableScript(phase)
            && !scriptApprovals.isApproved(scripts.source(for: phase), owner: owner, phase: phase) {
            scriptApprovals.approve(scripts.source(for: phase), owner: owner, phase: phase, byEditing: true)
            changed = true
        }
        if changed { scheduleSave() }
    }

    /// A copy made in Relay (duplicating, copying a folder) runs if what it was copied from would.
    func carryScriptApproval(from source: ScriptOwner, to copy: ScriptOwner, scripts: ScriptSet) {
        for phase in ScriptPhase.allCases where scripts.hasRunnableScript(phase)
            && scriptApprovals.isApproved(scripts.source(for: phase), owner: source, phase: phase) {
            scriptApprovals.approve(scripts.source(for: phase), owner: copy, phase: phase)
        }
    }

    /// The approvals saved on disk, without those for owners that no longer exist. While a
    /// workspace couldn't be read in full, some owners may only be missing for now, so nothing is
    /// pruned.
    func loadScriptApprovals(_ entries: [String: [String]]) {
        scriptApprovals.load(entries)
        guard unavailableWorkspaces.isEmpty, workspaceFileIssues.isEmpty else { return }
        var owners = Set(requests.keys.map { ScriptOwner.request($0).storageKey })
        for workspace in workspaces {
            for collection in workspace.collections {
                owners.insert(ScriptOwner.collection(collection.id).storageKey)
                for id in collection.items.allItemIds() where collection.items.item(withId: id)?.isFolder == true {
                    owners.insert(ScriptOwner.folder(id).storageKey)
                }
            }
        }
        scriptApprovals.prune(keepingOwners: owners)
    }

    /// Notices for the levels of `request` whose scripts are skipped because they aren't approved.
    func unapprovedScriptNotices(for request: HTTPRequestModel) -> [String] {
        scriptLevels(for: request).compactMap { level in
            guard level.scripts.isEnabled else { return nil }
            let phases = ScriptPhase.allCases.filter { !isScriptApproved(level.scripts, owner: level.owner, phase: $0) }
            guard !phases.isEmpty else { return nil }
            let name = level.name.isEmpty ? level.owner.kindLabel : "\(level.owner.kindLabel) “\(level.name)”"
            return "\(name)'s \(phases.map(\.label).joined(separator: " and ")) script didn't run: it changed outside Relay. Review it in the Scripts tab and click Allow."
        }
    }
}
