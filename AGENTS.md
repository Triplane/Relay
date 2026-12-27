# Relay

Relay is a native macOS HTTP client in the spirit of Postman or Insomnia, written in Swift and SwiftUI with AppKit where SwiftUI falls short. It sends HTTP, GraphQL, server-sent event and WebSocket requests, imports and exports OpenAPI, Postman and OpenCollection (Bruno) collections, runs Postman-style JavaScript request scripts, exports code through JavaScript generators, and includes an MCP server and a sidebar Agent that work on the user's requests.

This file is an orientation. The code and its comments are the reference, and a type's doc comment usually explains the rules it enforces.

## Dependencies

- Three Swift packages. [HighlighterSwift](https://github.com/smittytone/HighlighterSwift) (highlight.js in JavaScriptCore) and BorderBeamKit (the Agent prompt field's beam) are vendored in `ThirdParty/`, with versions and patches in each `VENDOR.md`. [Yams](https://github.com/jpsim/Yams) is resolved remotely and pinned in `Package.resolved`. A new package needs a strong case: keep Relay self-contained.
- BorderBeamKit's Metal shader is compiled by Xcode, so build with `xcodebuild`, not `swift build`.
- Request scripts bundle vendored JavaScript libraries (chai, lodash, crypto-js, moment, uuid, ajv, xml2js, cheerio), built by `ThirdParty/ScriptLibraries/build.sh`. Dynamic variables (`{{$guid}}`, `{{$randomEmail}}`, …) read word lists extracted from faker by `ThirdParty/DynamicVariableData/build.sh`. Tests check each `VENDOR.md`'s versions and hashes.

## Layout

- `Relay.xcodeproj`: the app plus `RelayTests` and `RelayUITests`. The version is in `Config/Version.xcconfig`. Signing lives in `Config/Base.xcconfig` (ad hoc, `com.example.relay`) and an ignored `Config/Signing.local.xcconfig` (see its `.example`). Keep signing settings out of the targets.
- `Relay/Models`: Codable value types (requests, responses, auth, settings, history, Agent chats).
- `Relay/Services`: `AppState` and its extensions (`AppState+*.swift`), `WindowState`, and one directory per area: `Networking`, `Auth`, `Streaming`, `Filtering` (JSONPath and XPath response filters), `Connections` (WebSocket), `GraphQL`, `Scripting`, `CodeGen`, `DynamicVariables`, `Import`, `Export`, `OpenAPI`, `Postman`, `OpenCollection`, `Documents` (the shared JSON/YAML tree, the only file that imports Yams), `WorkspaceFolders`, `Persistence`, `MCP`, `Agent` and `Intelligence` (AI providers).
- `Relay/Views`: the sidebar (`Sidebar/`, an `NSOutlineView` hosting SwiftUI rows), `RequestEditor/`, `ResponseInspector/`, `CodeEditor/`, `WorkspaceManager/`, `Settings/` and `Shared/` controls.
- `Docs/content`: the user docs, which also generate the in-app Help (`Relay/Resources/Help/relay-help.json`).
- `Fixtures/`: sample collections used by tests.

## State and Mutations

- `AppState` (`@Observable`) is the shared app model. Route every durable mutation through it, so autosave, undo and related state stay consistent. Undoable actions register through `UndoRegistrar` as one step each.
- `WindowState` holds per-window state: selection, the window's workspace, viewed history and the unsaved "phantom" draft. A history entry or phantom shown in a window is never a row in `AppState.requests`. Don't put window-local state on `AppState`, which has no "current" workspace.
- Views read `@Observable` state directly. Don't add a view-model layer.
- `AppState.Environment` holds everything `AppState` reaches outside itself for: the sender, script runner, connection driver, clocks, preferences and proxy. Tests replace it. Model and builder code doesn't read `UserDefaults`; `AppState.preferences` passes settings in.

## Workspaces and Persistence

- A workspace is a folder of JSON documents, one file per entity (`WorkspaceFileLayout`): `relay-workspace.json`, `environments/*.json`, and `collections/<slug>/` holding `collection.json`, a `<slug>.json` per request and a directory with a `folder.json` per folder. The directory a file sits in decides its parent. A workspace can live in a folder the user chose, or inside Relay's Application Support.
- A collection imported from an OpenAPI spec records the spec in `collection.json`'s `source` (its digest, and a `url` or a `path` relative to the workspace folder), and each request it made records its operation and a digest of the fields the spec set in `origin`, so an update (`OpenAPISync`, pure) can tell edited requests from untouched ones. Which spec URLs and files this Mac may check or read is per Mac, in `app-state.json`, never in the folder.
- `WorkspaceDocuments` is pure, and the same model always produces the same bytes. `WorkspaceFolderStore` writes only changed files, never overwrites a file that changed on disk (the workspace reloads instead), and never writes a read-only or unavailable workspace. A folder with unreadable files (bad JSON, merge conflicts, duplicate ids) makes the workspace read-only.
- Secrets never go in a workspace folder: secret variable values, auth credentials that aren't pure `{{references}}`, and client certificates stay on this Mac in a local store sealed with `FieldCipher`. History and OAuth tokens are always sealed.
- Everything else (drafts, history, cookies, globals, Agent chats, app state) is written by `StorageService` under `~/Library/Application Support/Relay/`.
- Saves are debounced through `AppState.scheduleSave()`; don't bypass it. A failed write is never dropped silently: it becomes a notice. A file that can't be decoded is skipped and never overwritten or deleted. Keep that guarantee for new persisted state.
- There's no migration from older formats. The fixtures are kept in the current format byte for byte; after a format change, rewrite them with `TEST_RUNNER_RELAY_REWRITE_SAMPLES=1` and the `SampleCollectionsTests` test.

## Variables, Auth and Settings

- Variable precedence, highest first: the request's folders (innermost first), the active environment, the collection, the workspace, then globals. Drafts skip folders and collections. `VariableResolver` expands `{{name}}` recursively, with limits on cycles, depth and length.
- Auth inherits by default across request, folders, collection, workspace and globals; the first level that doesn't inherit decides. A credential field is declared once, as a `.secret` field in its type's `AuthConfig.mapFields`, and everything that stores, seals or resolves credentials goes through it.
- Per-level settings (auth, variables, scripts, request settings, certificates) are read and written through `AppState.value(_:at:)` and `set(_:at:…)` in `AppState+Levels.swift`.

## Sending

`AppState.send` runs pre-request scripts, resolves variables, gets an OAuth 2 token, then calls `NetworkService`, which builds the `URLRequest`, applies and signs auth (`Relay/Services/Auth/`), and sends through one `URLSession` delegate that handles redirects, challenges, certificates and streaming. Post-response scripts run on the result, then it's recorded in history. A failure is a typed `SendFailure`, turned into a status-0 response only for display.

## Scripts

- Two JavaScriptCore engines share `Scripting/Core/JSCore.swift`: `ScriptRuntime` runs code generators (no host access) and `RequestScriptRunner` runs request scripts, one fresh context per send. Scripts run collection → folders → request.
- A script runs only after it's approved on this Mac (`ScriptApprovals`, by SHA-256 of its source). Scripts typed in Relay are approved as they're typed; imported, reloaded or MCP-written ones wait for the user's Allow. Never bypass approval.
- Scripting types are `nonisolated`, because a hop to the main actor from a host block would deadlock.
- Imported scripts keep their dialect (`pm.*`, `bru.*`). Relay's own snippets, completions and docs use `relay.*`.
- Resources are flattened into the app bundle, so their names must be unique, and only code generators start with `relaygen-`.

## MCP and the Agent

- `Relay/Services/MCP/` is a local MCP server on `127.0.0.1`. Each tool is an `MCPTool` registered in its group's `MCPTools+*.swift` file and listed in `MCPToolCatalog.tools`, with an output schema that `MCPOutputSchemaTests` checks. Tools run on the main actor and mutate through `AppState`.
- The sidebar Agent (`Relay/Services/Agent/`) is a ReAct loop over the user's AI providers and the same tools, scoped to its chat's workspace.
- Treat tool results as untrusted: assume the model has been misled by anything a tool returned. Secrets are hidden from every client by `MCPRedaction`. Sends, credential changes and edits that move credentials to another host need the user's approval (`AgentToolPolicy`). Don't add a tool that reveals a secret or skips a gate.
- Any feature that sends user data to an AI provider needs disclosure and the user's consent first (App Review guideline 5.1.2(i)), as the Agent's consent sheet does.

## Import and Export

- Importers (OpenAPI, Postman, OpenCollection, cURL) are pure and return an `ImportResult`. Exporters (Postman, OpenCollection) are the inverse of their importers: what the importer reads back is what was exported, and anything else is listed as a warning.
- A new model field must survive export and import or be warned about; the round-trip tests in `RelayTests/Export/` check this.
- Every import, export and cURL warning is a `ConversionWarning` case, whose `message` is the only place its English lives. Tests assert on cases, not wording.

## UI Guidance

- Keep Relay feeling like a native macOS tool: dense, keyboard-friendly and predictable. Keep the sidebar, editor and inspector panes; don't move to a landing-page or card-heavy layout.
- Write UI text the way Apple's HIG ("Writing") asks: short, plain and direct. Labels, buttons and menu items are a few words in title case; notes and placeholders are one brief sentence at most, and only when the control isn't self-explanatory. The UI says what something does, not why it was built that way. Design decisions, edge cases and tips belong in code comments, not in a label, alert or empty state.
- Main-window colors come from the `Theme` in the environment (`Relay/Views/Shared/Theme.swift`). Draw the accent with `theme.accentColor`, not `Color.accentColor`, and anything on the accent with `theme.accentForeground`.
- Font sizes and corner radii come from `Metrics`. Lay views out with spacing, frames or a `Layout`, not negative padding.
- Reuse the shared controls in `Relay/Views/Shared/` before making new ones: `InsetTextField` for single-line fields, `KeyValueEditorView`, `CapsulePicker`, badges, `FloatingPanel` for tooltips and completion lists.
- Work a view must do once it's laid out (focusing a field, revealing a line) goes through `PendingIntents`, not `DispatchQueue.main.async` or `Task {}`.
- Code that reads view hierarchies AppKit or SwiftUI built goes through `AppKitIntrospection`, which returns nil when the structure isn't what it expects.
- Keep existing accessibility identifiers; UI tests rely on them.
- Name controls with `.uiTarget("id")` rather than `.accessibilityIdentifier`. It wraps the accessibility identifier, and Relay's own builds use it to automate screen recordings such as the videos on relayhttp.com.

## Help and Acknowledgements

- Write help pages once, in `Docs/content`, then run `npm run build:help` in `Docs/` (after `npm install`) and commit the regenerated `relay-help.json`. `HelpLibraryTests` fails on a stale file.
- Third-party code, data and artwork must be credited in `Relay/Resources/Acknowledgements/`. A new package, a version bump of a vendored library or a change to BorderBeamKit fails `AcknowledgementLibraryTests` until its acknowledgement is updated.

## Tests and Verification

- Every target builds with `SWIFT_STRICT_CONCURRENCY = complete` and should stay free of concurrency warnings. The app defaults to MainActor isolation, so mark types used off the main actor `nonisolated`, and make test suites that touch `AppState` or views `@MainActor`.
- Add focused tests in `RelayTests` for models, the resolver, persistence, auth precedence, undo and `AppState` behavior. Build `AppState` with `AppState(persistsChanges: false, …)` and `.test(sender:…)` environments (`RelayTests/TestSupport/AppStateFactory.swift`) so a test never touches real data.
- `RelayUITests` launch with `XCUIApplication.skippingOnboarding()`, which keeps the app in a temporary folder with in-memory keys.
- Commands (the first build needs network access to resolve Yams):
  - `xcodebuild -resolvePackageDependencies -project Relay.xcodeproj -scheme Relay -derivedDataPath /private/tmp/RelayDerivedData`
  - `xcodebuild -project Relay.xcodeproj -scheme Relay -configuration Debug -destination platform=macOS -derivedDataPath /private/tmp/RelayDerivedData CODE_SIGNING_ALLOWED=NO build`
  - `xcodebuild -project Relay.xcodeproj -scheme Relay -configuration Debug -destination platform=macOS -derivedDataPath /private/tmp/RelayDerivedData CODE_SIGNING_ALLOWED=NO -only-testing:RelayTests test`
