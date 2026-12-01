# Contributing

Thanks for helping with Relay.

## Before you start

- Read `AGENTS.md`. It describes the architecture, how state and undo work, the UI writing rules and the test conventions, and it's kept current.
- Discuss large features in an issue before writing them. Small, focused pull requests are easiest to review.

## Building and testing

Build with Xcode or `xcodebuild` (not `swift build`; the app has Metal shaders). The commands are in `README.md`.

Every change needs `RelayTests` passing, and no new compiler or concurrency warnings: every target builds with complete strict concurrency checking. Add focused tests for model, persistence, resolver and `AppState` behavior.

If you change the docs in `Docs/content`, rebuild the Help window's content with `npm install` and `npm run build:help` in `Docs/`, and commit `Relay/Resources/Help/relay-help.json` with your change.

## How pull requests are merged

Relay is developed in a private repository, and this one is synced from it. A pull request merged here is squashed and brought into the private repository, and it comes back in a later sync commit with you credited as a co-author.

## License

Contributions are licensed under the MIT license in `LICENSE`, the same terms the project is under. There's no separate contributor agreement.
