import CoreGraphics

/// Font sizes and corner radii by role, for views that set them by hand rather than with a text
/// style. New code uses these rather than literals; existing literals are replaced as the views
/// around them are worked on. Bars have their own metrics (`TabBarMetrics`, `BottomBarMetrics`).
nonisolated enum Metrics {
    nonisolated enum FontSize {
        /// Small labels set off from their row, such as a breadcrumb's separator.
        static let caption: CGFloat = 11
        /// Secondary text in rows, footers and status lines, such as a URL beside its method.
        static let secondary: CGFloat = 12
        /// Body text and headings in panes, the size of a standard control's label.
        static let body: CGFloat = 13
        /// Small icons beside secondary text, such as a footer button's.
        static let smallIcon: CGFloat = 11
        /// Icons in a header's buttons.
        static let headerIcon: CGFloat = 13
        /// The filled plus beside a table's add-row label, such as Add Parameter.
        static let addRowIcon: CGFloat = 16
    }

    nonisolated enum CornerRadius {
        /// A bordered inset field's ring.
        static let field: CGFloat = 6
        /// The inline rename field laid over a sidebar row.
        static let renameField: CGFloat = 5
    }
}
