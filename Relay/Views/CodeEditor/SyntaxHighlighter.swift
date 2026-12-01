import AppKit
import SwiftUI
import Highlighter

/// A highlighting theme with light and dark variants, chosen in Settings → General. Only themes
/// that ship as a pair are offered, so the code colors can follow the app's appearance.
nonisolated enum CodeTheme: String, CaseIterable, Identifiable, Sendable {
    case a11y
    case architects = "ia"
    case atelierCave
    case atelierDune
    case atelierEstuary
    case atelierForest
    case atelierHeath
    case atelierLakeside
    case atelierPlateau
    case atelierSavanna
    case atelierSeaside
    case atelierSulphurpool
    case atomOne
    case brushTrees
    case classic
    case classicIDE = "visualStudio"
    case earth
    case edge
    case equilibrium
    case equilibriumGray
    case forest
    case gradient
    case grayscale
    case gruvbox
    case harmonic16
    case heetch
    case horizon
    case humanoid
    case isblEditor
    case kimbie
    case material = "google"
    case nnfx
    case overflow = "stackOverflow"
    case panda
    case paperColor
    case paraiso
    case qtCreator
    case relay = "github"
    case rosePine
    case sea
    case silk
    case solarFlare
    case solarized
    case summerfruit
    case synthMidnightTerminal
    case tokyoNight
    case tomorrow
    case unikitty
    case xcode

    static let storageKey = "codeTheme"
    static let defaultTheme = CodeTheme.relay

    /// The theme saved in Settings, for code outside a view that can't use `@AppStorage`.
    static var current: CodeTheme {
        UserDefaults.standard.string(forKey: storageKey).flatMap(CodeTheme.init(rawValue:)) ?? defaultTheme
    }

    var id: Self { self }

    var label: String {
        switch self {
        case .a11y: "A11y"
        case .architects: "Architects"
        case .atelierCave: "Atelier Cave"
        case .atelierDune: "Atelier Dune"
        case .atelierEstuary: "Atelier Estuary"
        case .atelierForest: "Atelier Forest"
        case .atelierHeath: "Atelier Heath"
        case .atelierLakeside: "Atelier Lakeside"
        case .atelierPlateau: "Atelier Plateau"
        case .atelierSavanna: "Atelier Savanna"
        case .atelierSeaside: "Atelier Seaside"
        case .atelierSulphurpool: "Atelier Sulphurpool"
        case .atomOne: "Atom One"
        case .brushTrees: "Brush Trees"
        case .classic: "Classic"
        case .classicIDE: "Classic IDE"
        case .earth: "Earth"
        case .edge: "Edge"
        case .equilibrium: "Equilibrium"
        case .equilibriumGray: "Equilibrium Gray"
        case .forest: "Forest"
        case .gradient: "Gradient"
        case .grayscale: "Grayscale"
        case .gruvbox: "Gruvbox"
        case .harmonic16: "Harmonic16"
        case .heetch: "Heetch"
        case .horizon: "Horizon"
        case .humanoid: "Humanoid"
        case .isblEditor: "ISBL Editor"
        case .kimbie: "Kimbie"
        case .material: "Material"
        case .nnfx: "NNFX"
        case .overflow: "Overflow"
        case .panda: "Panda"
        case .paperColor: "PaperColor"
        case .paraiso: "Paraíso"
        case .qtCreator: "Qt Creator"
        case .relay: "Relay"
        case .rosePine: "Rosé Pine"
        case .sea: "Sea"
        case .silk: "Silk"
        case .solarFlare: "Solar Flare"
        case .solarized: "Solarized"
        case .summerfruit: "Summerfruit"
        case .synthMidnightTerminal: "Synth Midnight Terminal"
        case .tokyoNight: "Tokyo Night"
        case .tomorrow: "Tomorrow"
        case .unikitty: "Unikitty"
        case .xcode: "Xcode"
        }
    }

    /// The highlight.js stylesheet names for the light and dark variants. Relay's own themes
    /// (`relay-theme-*`, in `Relay/Resources/CodeThemes`) are loaded from the app bundle, the rest
    /// from HighlighterSwift's.
    var themeNames: (light: String, dark: String) {
        switch self {
        case .a11y: ("a11y-light", "a11y-dark")
        case .architects: ("ia-light", "ia-dark")
        case .atelierCave: ("atelier-cave-light", "atelier-cave-dark")
        case .atelierDune: ("atelier-dune-light", "atelier-dune-dark")
        case .atelierEstuary: ("atelier-estuary-light", "atelier-estuary-dark")
        case .atelierForest: ("atelier-forest-light", "atelier-forest-dark")
        case .atelierHeath: ("atelier-heath-light", "atelier-heath-dark")
        case .atelierLakeside: ("atelier-lakeside-light", "atelier-lakeside-dark")
        case .atelierPlateau: ("atelier-plateau-light", "atelier-plateau-dark")
        case .atelierSavanna: ("atelier-savanna-light", "atelier-savanna-dark")
        case .atelierSeaside: ("atelier-seaside-light", "atelier-seaside-dark")
        case .atelierSulphurpool: ("atelier-sulphurpool-light", "atelier-sulphurpool-dark")
        case .atomOne: ("atom-one-light", "atom-one-dark")
        case .brushTrees: ("brush-trees-light", "brush-trees-dark")
        case .classic: ("classic-light", "classic-dark")
        case .classicIDE: ("vs-light", "vs-dark")
        case .earth: ("relay-theme-earth-light", "relay-theme-earth-dark")
        case .edge: ("edge-light", "edge-dark")
        case .equilibrium: ("equilibrium-light", "equilibrium-dark")
        case .equilibriumGray: ("equilibrium-gray-light", "equilibrium-gray-dark")
        case .forest: ("relay-theme-forest-light", "relay-theme-forest-dark")
        case .gradient: ("gradient-light", "gradient-dark")
        case .grayscale: ("grayscale-light", "grayscale-dark")
        case .gruvbox: ("gruvbox-light", "gruvbox-dark")
        case .harmonic16: ("harmonic16-light", "harmonic16-dark")
        case .heetch: ("heetch-light", "heetch-dark")
        case .horizon: ("horizon-light", "horizon-dark")
        case .humanoid: ("humanoid-light", "humanoid-dark")
        case .isblEditor: ("isbl-editor-light", "isbl-editor-dark")
        case .kimbie: ("kimbie-light", "kimbie-dark")
        case .material: ("google-light", "google-dark")
        case .nnfx: ("nnfx-light", "nnfx-dark")
        case .overflow: ("stackoverflow-light", "stackoverflow-dark")
        case .panda: ("panda-syntax-light", "panda-syntax-dark")
        case .paperColor: ("papercolor-light", "papercolor-dark")
        case .paraiso: ("paraiso-light", "paraiso-dark")
        case .qtCreator: ("qtcreator_light", "qtcreator_dark")
        case .relay: ("github", "github-dark")
        case .rosePine: ("rose-pine-dawn", "rose-pine")
        case .sea: ("relay-theme-sea-light", "relay-theme-sea-dark")
        case .silk: ("silk-light", "silk-dark")
        case .solarFlare: ("solar-flare-light", "solar-flare")
        case .solarized: ("solarized-light", "solarized-dark")
        case .summerfruit: ("summerfruit-light", "summerfruit-dark")
        case .synthMidnightTerminal: ("synth-midnight-terminal-light", "synth-midnight-terminal-dark")
        case .tokyoNight: ("tokyo-night-light", "tokyo-night-dark")
        case .tomorrow: ("tomorrow", "tomorrow-night")
        case .unikitty: ("unikitty-light", "unikitty-dark")
        case .xcode: ("xcode", "xcode-dusk")
        }
    }
}

/// A theme in its light or dark variant. highlight.js themes use fixed colors, so text has to be
/// highlighted again when the appearance or the theme changes.
nonisolated struct CodeAppearance: Hashable, Sendable {
    var theme: CodeTheme
    var isDark: Bool

    static let light = CodeAppearance(theme: .defaultTheme, isDark: false)
    static let dark = CodeAppearance(theme: .defaultTheme, isDark: true)

    var themeName: String {
        isDark ? theme.themeNames.dark : theme.themeNames.light
    }

    init(theme: CodeTheme, isDark: Bool) {
        self.theme = theme
        self.isDark = isDark
    }

    init(_ scheme: ColorScheme, theme: CodeTheme) {
        self.init(theme: theme, isDark: scheme == .dark)
    }

    init(_ appearance: NSAppearance, theme: CodeTheme) {
        self.init(theme: theme, isDark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }
}

nonisolated enum HighlightWaitPolicy: Sendable {
    /// Block until the engine is free. For background tasks and tests.
    case wait
    /// Return nil rather than wait for a busy engine, start a cold one, or highlight more than
    /// `SyntaxHighlighter.inlineByteLimit`. For main-thread callers that fall back to highlighting
    /// asynchronously.
    case onlyIfIdle
}

/// The app's one highlight.js engine.
///
/// `Highlighter` owns a JavaScriptCore context and mutable theme state, so every call is
/// serialised by a lock. Calls are synchronous and safe from any thread. A single engine switches
/// theme on demand; appearance and theme changes are rare and a second context would cost another
/// ~1 MB of JavaScript to evaluate.
nonisolated final class SyntaxHighlighter: @unchecked Sendable {
    static let shared = SyntaxHighlighter()

    // NSFont is immutable, so sharing these across threads is safe.
    nonisolated(unsafe) static let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    nonisolated(unsafe) static let boldCodeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    nonisolated(unsafe) static let italicCodeFont: NSFont = {
        let descriptor = codeFont.fontDescriptor.withSymbolicTraits(.italic)
        return NSFont(descriptor: descriptor, size: codeFont.pointSize) ?? codeFont
    }()

    // Highlighting costs roughly 7 ms per KB of pretty-printed JSON and 4 ms per KB of JavaScript,
    // growing linearly: highlight.js itself takes about a quarter of that and HighlighterSwift's
    // conversion of its HTML into an attributed string the rest. Measured with
    // `SyntaxHighlighterBenchmarks` on an Apple silicon Mac in Release, unsigned:
    //
    //   size     json     javascript
    //   2 KB     16 ms    10 ms
    //   16 KB    111 ms   63 ms
    //   64 KB    425 ms   253 ms
    //   128 KB   849 ms   506 ms
    //   256 KB   1.77 s   1.03 s
    //
    // A signed build runs under the hardened runtime without the JIT entitlement, so its
    // JavaScript share is slower still.

    /// Text longer than this many UTF-8 bytes is shown plain. Larger bodies take over a second to
    /// highlight, which is longer than a response is worth waiting for.
    static let maximumHighlightedBytes = 128 * 1024

    /// The largest text `HighlightWaitPolicy.onlyIfIdle` highlights synchronously on the main
    /// thread: about a frame's worth of work.
    static let inlineByteLimit = 2 * 1024

    static var plainAttributes: [NSAttributedString.Key: Any] {
        [.font: codeFont, .foregroundColor: NSColor.labelColor]
    }

    static func plain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: plainAttributes)
    }

    private let lock = NSLock()
    private var engine: Highlighter?
    private var engineAppearance: CodeAppearance?
    /// The theme's color for unclassed text, replaced by `labelColor` so plain runs match the UI.
    private var baseColor: NSColor?
    private var themeBoldFont: NSFont?
    private var themeItalicFont: NSFont?

    /// Highlights `text`, returning plain text for `.plainText`, text over the size cap, or when
    /// highlight.js fails. Returns nil only if the current task is cancelled first, or when
    /// `waiting` is `.onlyIfIdle` and the highlight cannot run right now. `byteLimit` exists so
    /// benchmarks can measure sizes above the cap.
    func highlight(
        _ text: String,
        language: CodeLanguage,
        appearance: CodeAppearance,
        waiting: HighlightWaitPolicy = .wait,
        byteLimit: Int = SyntaxHighlighter.maximumHighlightedBytes
    ) -> NSAttributedString? {
        let byteCount = text.utf8.count
        guard let languageName = language.hljsName, byteCount > 0, byteCount <= byteLimit else {
            return Self.plain(text)
        }

        switch waiting {
        case .wait:
            guard !Task.isCancelled else { return nil }
            lock.lock()
        case .onlyIfIdle:
            guard byteCount <= Self.inlineByteLimit, lock.try() else { return nil }
            guard engine != nil else {
                lock.unlock()
                return nil
            }
        }
        defer { lock.unlock() }

        // Waiting for the lock may have taken a while.
        guard !Task.isCancelled else { return nil }
        guard let engine = prepareEngine(for: appearance),
              let result = engine.highlight(text, as: languageName),
              result.string == text else {
            return Self.plain(text)
        }
        return normalise(result)
    }

    /// Starts the engine so the first editor to appear doesn't pay for it. Call off the main thread.
    func warmUp(appearance: CodeAppearance) {
        lock.lock()
        defer { lock.unlock() }
        _ = prepareEngine(for: appearance)
    }

    /// The grammar names the bundled highlight.js knows.
    func supportedLanguageNames() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return prepareEngine(for: engineAppearance ?? .light)?.supportedLanguages() ?? []
    }

    // MARK: - Private

    /// Caller holds `lock`.
    private func prepareEngine(for appearance: CodeAppearance) -> Highlighter? {
        if engine == nil {
            guard let created = Highlighter() else { return nil }
            created.ignoreIllegals = true
            engine = created
        }
        guard let engine else { return nil }

        if engineAppearance != appearance {
            guard Self.applyTheme(named: appearance.themeName, to: engine) else { return nil }
            engine.theme.setCodeFont(Self.codeFont)
            themeBoldFont = engine.theme.boldCodeFont
            themeItalicFont = engine.theme.italicCodeFont
            baseColor = engine.highlight(" ", as: "plaintext")?
                .attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            engineAppearance = appearance
        }
        return engine
    }

    /// Applies a stylesheet from the app bundle if there is one, else HighlighterSwift's of that name.
    private static func applyTheme(named name: String, to engine: Highlighter) -> Bool {
        guard let url = Bundle.main.url(forResource: name, withExtension: "css") else {
            return engine.setTheme(name)
        }
        guard let css = try? String(contentsOf: url, encoding: .utf8) else { return false }
        engine.setTheme(css: css, named: name)
        return true
    }

    /// Rebuilds `result` with only a font and a color per run. Drops the theme's paragraph style
    /// and background colors, swaps the theme's unclassed color for `labelColor`, and replaces the
    /// theme's bold and italic fonts, which it derives by family name and so may not be real SF
    /// Mono faces. Caller holds `lock`.
    private func normalise(_ result: NSAttributedString) -> NSAttributedString {
        let output = NSMutableAttributedString(string: result.string)
        let fullRange = NSRange(location: 0, length: result.length)
        output.beginEditing()
        result.enumerateAttributes(in: fullRange) { attributes, range, _ in
            var color = attributes[.foregroundColor] as? NSColor ?? NSColor.labelColor
            if let baseColor, color.isEqual(baseColor) {
                color = NSColor.labelColor
            }
            output.setAttributes([.font: font(for: attributes[.font] as? NSFont), .foregroundColor: color], range: range)
        }
        output.endEditing()
        return output
    }

    private func font(for themeFont: NSFont?) -> NSFont {
        guard let themeFont, themeFont != Self.codeFont else { return Self.codeFont }
        if themeFont == themeBoldFont { return Self.boldCodeFont }
        if themeFont == themeItalicFont { return Self.italicCodeFont }
        return Self.codeFont
    }
}
