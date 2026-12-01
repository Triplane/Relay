import AppKit

/// Finishes work before the app quits (pending saves, history writes, Agent turns, and open
/// connections, whose servers get a close frame and whose transcripts reach history), and
/// connects help to the Help menu's search field.
final class RelayAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?
    weak var agent: AgentController?

    /// The longest quitting waits for that work, so a hung save or connection can't stop it.
    static let terminationTimeout: Duration = .seconds(3)

    private var helpMenuSearch: HelpMenuSearchHandler?

    /// Lists help pages in the search field AppKit adds to the Help menu. `open` shows a page.
    func registerHelpMenuSearch(open: @escaping @MainActor (String) -> Void) {
        guard helpMenuSearch == nil else { return }
        let handler = HelpMenuSearchHandler(open: open)
        helpMenuSearch = handler
        NSApp.registerUserInterfaceItemSearchHandler(handler)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let appState = self.appState
        let agent = self.agent
        // Before the load finishes there's nothing of the user's to save yet.
        guard appState?.hasLoadedFromDisk == true || agent?.hasWorkToFinish == true else { return .terminateNow }
        Task {
            await Self.run(within: Self.terminationTimeout) {
                // Agent turns first: one may be sending, and its history is written with the rest.
                await agent?.prepareForTermination()
                await appState?.prepareForTermination()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Runs `work`, returning when it finishes or `timeout` passes, whichever is first. The work
    /// isn't cancelled: the process is about to end anyway.
    static func run(within timeout: Duration, _ work: @escaping @MainActor () async -> Void) async {
        let once = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            once.continuation = continuation
            Task {
                await work()
                once.resume()
            }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume()
            }
        }
    }

    private final class ResumeOnce {
        var continuation: CheckedContinuation<Void, Never>?

        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }
}
