import Foundation

/// A problem in an editor's text, such as a script's syntax error: underlined in the text, badged
/// in the gutter and explained in a tooltip.
nonisolated struct CodeDiagnostic: Hashable, Sendable {
    /// The text to underline, in UTF-16 units; never empty.
    var range: NSRange
    var message: String

    /// Where this diagnostic is after an edit replaces `editedRange` with `replacementLength`
    /// units: unchanged before the edit, shifted after it, and nil where the edit overlaps or
    /// touches it, since typing against the marked text may well have fixed it.
    func adjusted(forEditIn editedRange: NSRange, replacementLength: Int) -> CodeDiagnostic? {
        if NSMaxRange(range) < editedRange.location {
            return self
        }
        if range.location > NSMaxRange(editedRange) {
            var shifted = self
            shifted.range.location += replacementLength - editedRange.length
            return shifted
        }
        return nil
    }
}
