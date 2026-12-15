import AppKit

/// Finds a query in text: as typed or as a regular expression, ignoring case or not, anywhere or
/// as a whole word. Pure, so it runs off the main actor on large bodies.
nonisolated enum TextSearch {
    /// Matches past this many aren't marked; the count shows as "10,000+".
    static let maximumMatches = 10_000

    struct Options: Equatable, Sendable {
        var matchesCase = false
        var matchesWholeWord = false
        var usesRegularExpression = false
    }

    struct Result: Equatable, Sendable {
        /// The matches in order, as UTF-16 ranges, none overlapping or empty.
        var ranges: [NSRange]
        /// Whether matching stopped at the limit, so there are more matches than `ranges` holds.
        var isTruncated: Bool
        /// Whether the query isn't a valid regular expression.
        var isInvalidPattern = false

        static let empty = Result(ranges: [], isTruncated: false)
    }

    /// Every match of `query` in `text`, up to `limit`, or nil if the current task is cancelled first.
    static func matches(
        of query: String,
        in text: String,
        options: Options = Options(),
        limit: Int = maximumMatches
    ) -> Result? {
        let text = text as NSString
        let length = text.length
        guard !query.isEmpty, length > 0 else { return .empty }

        if options.usesRegularExpression {
            let regex: NSRegularExpression
            do {
                regex = try NSRegularExpression(
                    pattern: query,
                    options: options.matchesCase ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive]
                )
            } catch {
                return Result(ranges: [], isTruncated: false, isInvalidPattern: true)
            }
            var ranges: [NSRange] = []
            var isTruncated = false
            var isCancelled = false
            regex.enumerateMatches(in: text as String, range: NSRange(location: 0, length: length)) { match, _, stop in
                if ranges.count.isMultiple(of: 256), Task.isCancelled {
                    isCancelled = true
                    stop.pointee = true
                    return
                }
                guard let range = match?.range, range.length > 0,
                      !options.matchesWholeWord || isWholeWord(range, in: text) else { return }
                if ranges.count == limit {
                    isTruncated = true
                    stop.pointee = true
                    return
                }
                ranges.append(range)
            }
            return isCancelled ? nil : Result(ranges: ranges, isTruncated: isTruncated)
        }

        var ranges: [NSRange] = []
        var location = 0
        var checked = 0
        while location < length {
            checked += 1
            if checked.isMultiple(of: 256), Task.isCancelled { return nil }
            let found = text.range(
                of: query,
                options: options.matchesCase ? [] : .caseInsensitive,
                range: NSRange(location: location, length: length - location)
            )
            guard found.location != NSNotFound else { break }
            // A match inside a longer word may be followed by one that's a word of its own,
            // such as the second "aa" in "aaa aa", so only step past its first character.
            if options.matchesWholeWord, !isWholeWord(found, in: text) {
                location = found.location + 1
                continue
            }
            if ranges.count == limit {
                return Result(ranges: ranges, isTruncated: true)
            }
            ranges.append(found)
            location = max(NSMaxRange(found), location + 1)
        }
        return Result(ranges: ranges, isTruncated: false)
    }

    /// Whether `range` doesn't start or end in the middle of a word: at each end, either the
    /// match's own character or its neighbor outside it isn't a word character, as in Xcode and
    /// VS Code, so "-x" is a whole word in "a-x".
    static func isWholeWord(_ range: NSRange, in text: NSString) -> Bool {
        guard range.length > 0 else { return false }
        let end = NSMaxRange(range)
        let startsWord = range.location == 0
            || !isWordCharacter(text.character(at: range.location - 1))
            || !isWordCharacter(text.character(at: range.location))
        let endsWord = end == text.length
            || !isWordCharacter(text.character(at: end))
            || !isWordCharacter(text.character(at: end - 1))
        return startsWord && endsWord
    }

    /// Letters, digits and the underscore. Each half of a surrogate pair counts as a letter, so an
    /// emoji or a supplementary-plane letter doesn't split a word.
    private static func isWordCharacter(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    /// The first of `ranges` (sorted) that starts at or after `location`, wrapping round to the
    /// first; nil when there are none.
    static func index(in ranges: [NSRange], atOrAfter location: Int) -> Int? {
        guard !ranges.isEmpty else { return nil }
        var low = 0
        var high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].location < location {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low < ranges.count ? low : 0
    }

    /// The search field's count: "3 of 12", "No Matches" or "Invalid Regex".
    static func status(matchCount: Int, isTruncated: Bool, currentIndex: Int?, isInvalidPattern: Bool = false) -> String {
        guard !isInvalidPattern else { return "Invalid Regex" }
        guard matchCount > 0 else { return "No Matches" }
        let total = matchCount.formatted() + (isTruncated ? "+" : "")
        let current = (currentIndex ?? 0) + 1
        return "\(current.formatted()) of \(total)"
    }
}

/// The search options, remembered between searches and launches.
nonisolated enum CodeSearchPreferences {
    static let matchesCaseKey = "CodeSearch.matchesCase"
    static let matchesWholeWordKey = "CodeSearch.matchesWholeWord"
    static let usesRegularExpressionKey = "CodeSearch.usesRegularExpression"
}

/// A search in a `HighlightedCodeView`: the query, its matches and which one is current.
/// `CodeSearchBar` edits it, and the view attaches its container, which marks the matches.
@MainActor
@Observable
final class CodeSearch {
    /// Whether the search field is showing. Matches are marked only while it is.
    private(set) var isPresented = false
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            // Narrowing or widening the query keeps to the match the reader was on.
            anchor = currentMatchLocation
            scheduleSearch(revealing: true)
        }
    }
    var options = TextSearch.Options() {
        didSet {
            guard options != oldValue else { return }
            anchor = currentMatchLocation
            scheduleSearch(revealing: true)
        }
    }
    /// Asks the field for the caret, until it's fulfilled.
    var focusRequest = false

    private(set) var matchCount = 0
    private(set) var isTruncated = false
    private(set) var isInvalidPattern = false
    private(set) var currentIndex: Int?
    /// The query the matches are for; nil until the first search since the field was shown.
    private(set) var searchedQuery: String?

    /// Text this long or longer waits for typing to pause before it's searched.
    static let debounceLength = 512 * 1024
    static let debounce: Duration = .milliseconds(150)

    @ObservationIgnored private weak var container: CodeEditorContainerView?
    @ObservationIgnored private var ranges: [NSRange] = []
    /// Where the next search picks its current match from; nil for the top of what's visible.
    @ObservationIgnored private var anchor: Int?
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// Bumped by every search, so a slower earlier result never lands over a later one.
    @ObservationIgnored private var generation = 0

    /// The field's count, or nil while there's nothing to count.
    var status: String? {
        guard !query.isEmpty, searchedQuery != nil else { return nil }
        return TextSearch.status(
            matchCount: matchCount,
            isTruncated: isTruncated,
            currentIndex: currentIndex,
            isInvalidPattern: isInvalidPattern
        )
    }

    private var currentMatchLocation: Int? {
        guard let currentIndex, currentIndex < ranges.count else { return nil }
        return ranges[currentIndex].location
    }

    /// Makes `container` the view this search marks. Called on every update, so it does nothing
    /// for the container already attached.
    func attach(_ container: CodeEditorContainerView) {
        guard container !== self.container else { return }
        self.container = container
        anchor = nil
        scheduleSearch(revealing: isPresented)
    }

    /// Searches again once the attached view's text has been replaced, such as by another response.
    /// The old marks went with the old text.
    func textDidChange() {
        container?.showSearchMatches([], current: nil)
        ranges = []
        anchor = nil
        scheduleSearch(revealing: true)
    }

    /// Shows the field and puts the caret in it.
    func present() {
        focusRequest = true
        guard !isPresented else { return }
        isPresented = true
        anchor = nil
        scheduleSearch(revealing: true)
    }

    /// Hides the field and its marks, leaving the current match selected, as Safari does, so it
    /// can be copied.
    func dismiss() {
        guard isPresented else { return }
        isPresented = false
        focusRequest = false
        pending?.cancel()
        generation += 1

        if let container {
            let textView = container.textView
            textView.window?.makeFirstResponder(textView)
            if let currentIndex, currentIndex < ranges.count,
               NSMaxRange(ranges[currentIndex]) <= (textView.string as NSString).length {
                textView.setSelectedRange(ranges[currentIndex])
            }
            container.showSearchMatches([], current: nil)
        }
        ranges = []
        matchCount = 0
        isTruncated = false
        isInvalidPattern = false
        currentIndex = nil
        searchedQuery = nil
    }

    func next() {
        step(by: 1)
    }

    func previous() {
        step(by: -1)
    }

    private func step(by offset: Int) {
        guard !ranges.isEmpty else { return }
        let index = currentIndex.map { ($0 + offset + ranges.count) % ranges.count } ?? (offset > 0 ? 0 : ranges.count - 1)
        currentIndex = index
        container?.setCurrentSearchMatch(index)
        container?.revealCurrentSearchMatch(indicating: true)
    }

    // MARK: Searching

    /// Finds the query's matches off the main actor and marks them. Results always land
    /// asynchronously, so a search started while SwiftUI updates the view doesn't change
    /// observed state during the update.
    private func scheduleSearch(revealing: Bool) {
        pending?.cancel()
        generation += 1
        let generation = generation
        let query = isPresented ? query : ""
        let options = options
        let text = container?.textView.string ?? ""
        let delay = !query.isEmpty && (text as NSString).length >= Self.debounceLength ? Self.debounce : .zero

        pending = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) {
                TextSearch.matches(of: query, in: text, options: options)
            }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, let result, !Task.isCancelled, self.generation == generation else { return }
            self.show(result, for: query, revealing: revealing)
        }
    }

    private func show(_ result: TextSearch.Result, for query: String, revealing: Bool) {
        ranges = result.ranges
        matchCount = result.ranges.count
        isTruncated = result.isTruncated
        isInvalidPattern = result.isInvalidPattern
        searchedQuery = isPresented ? query : nil
        let location = anchor ?? container?.firstVisibleCharacterIndex ?? 0
        currentIndex = TextSearch.index(in: ranges, atOrAfter: location)
        container?.showSearchMatches(ranges, current: currentIndex)
        if revealing, currentIndex != nil {
            container?.revealCurrentSearchMatch(indicating: false)
        }
    }
}
