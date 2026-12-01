# Vendored HighlighterSwift

[HighlighterSwift](https://github.com/smittytone/HighlighterSwift) 3.1.0
(`fe7aae9c9b31d3b296fd3d2dd575e1a207bb29e0`), MIT (`LICENCE.md`), used as a
local Swift package so Relay can ship its own highlight.js themes. Upstream
loads a theme only from a CSS file in its own resource bundle, and `Theme`'s
initializer is internal.

Copied from the tag: `Package.swift`, `Sources/`, `Tests/`, `LICENCE.md`,
`README.md` and `CHANGELOG.md`.

## Patches

Marked `RELAY PATCH` in the source.

- `Highlighter.setTheme(css:named:)` applies a theme from CSS text. Relay's
  `SyntaxHighlighter` uses it for the stylesheets in
  `Relay/Resources/CodeThemes/`.

To update, copy the same files from a new tag and reapply the patches.
