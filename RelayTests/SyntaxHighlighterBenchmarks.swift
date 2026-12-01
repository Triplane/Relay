import Foundation
import Testing
@testable import Relay

/// Times highlighting at several sizes, to choose `SyntaxHighlighter.maximumHighlightedBytes`.
/// Run in Release with `TEST_RUNNER_RELAY_BENCHMARK=1`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RELAY_BENCHMARK"] != nil))
struct SyntaxHighlighterBenchmarks {
    /// Dense string pairs are the worst case: every quote becomes an HTML entity to decode.
    private func prettyJSON(bytes: Int) -> String {
        var lines = ["["]
        var size = 2
        var index = 0
        while size < bytes {
            let line = #"  { "key\#(index)": "value \#(index)", "flag": true, "count": \#(index) },"#
            lines.append(line)
            size += line.utf8.count + 1
            index += 1
        }
        lines.append("  {}\n]")
        return lines.joined(separator: "\n")
    }

    private func javascript(bytes: Int) -> String {
        let chunk = """
        // Fetches a thing.
        async function fetchThing(id) {
          const response = await fetch(`https://example.com/things/${id}`, { method: 'GET' });
          if (!response.ok) { throw new Error("failed: " + response.status); }
          return response.json();
        }

        """
        return String(repeating: chunk, count: max(1, bytes / chunk.utf8.count))
    }

    @Test func timeHighlighting() {
        SyntaxHighlighter.shared.warmUp(appearance: .light)
        let clock = ContinuousClock()
        var rows = ["size      json        javascript"]
        for kilobytes in [2, 4, 8, 16, 32, 64, 128, 256, 512] {
            let bytes = kilobytes * 1024
            let jsonText = prettyJSON(bytes: bytes)
            let jsText = javascript(bytes: bytes)
            let json = clock.measure {
                _ = SyntaxHighlighter.shared.highlight(jsonText, language: .json, appearance: .light, byteLimit: .max)
            }
            let js = clock.measure {
                _ = SyntaxHighlighter.shared.highlight(jsText, language: .javascript, appearance: .light, byteLimit: .max)
            }
            rows.append("\(kilobytes) KB".padding(toLength: 10, withPad: " ", startingAt: 0)
                + "\(json)".padding(toLength: 12, withPad: " ", startingAt: 0) + "\(js)")
        }
        let table = rows.joined(separator: "\n")
        print(table)
        Attachment.record(table, named: "highlight-timings.txt")
    }
}
