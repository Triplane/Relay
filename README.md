<img width="240" alt="relay-logo" src="https://github.com/user-attachments/assets/e45c2950-62a7-4eb3-a675-8a70730aa478" />

[![CI](https://github.com/Triplane/Relay/actions/workflows/ci.yml/badge.svg)](https://github.com/Triplane/Relay/actions/workflows/ci.yml)

---

<img width="680" alt="scripts" src="https://github.com/user-attachments/assets/a865e279-847b-4956-80e5-42d2c994358e" />

Relay is a native macOS API client written in Swift and SwiftUI. It supports HTTP, GraphQL, SSE and bidirectional WebSocket messages, and features many of the things you'd expect an API client to: collections, auth presets, environments, variables, scripts, automated tests and more. Like basically every other app in 2026 it features an MCP server as well as an agent sidebar that integrates with the provider of your choice (bring your own API key).

Relay supports importing OpenAPI 3 as well as importing and exporting Postman collections and Bruno's OpenCollection format.


## Development

Relay requires macOS 26 or later, Xcode 26 or later and Node.js 20 or later (to rebuild help docs).

Clone the repository and run:

```sh
xcodebuild -project Relay.xcodeproj -scheme Relay -configuration Debug \
  -destination platform=macOS -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO build
```

Build with Xcode or `xcodebuild`, which will compile the Metal shaders necessary to power a few visual effects in the interface.

## Test

```sh
xcodebuild -project Relay.xcodeproj -scheme Relay -configuration Debug \
  -destination platform=macOS -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO -only-testing:RelayTests test
```

## Docs

Relay uses MDX files to document its features in `Docs/content`. Docs are compiled into the app's built-in help menu.

To rebuild docs, run:
```sh
cd Docs && npm install && npm run build:help
```

## Contributing

Issues and pull requests are welcome, although not everything will be merged. See `CONTRIBUTING.md` for contribution guidelines.

Report security problems as described in `SECURITY.md`.

## License

The source code in this repository is licensed under the MIT license, © 2026 Triplane LLC. See `LICENSE`. Third-party components are under their own licenses, listed in Help → Acknowledgements.

## Trademarks and forks

The MIT license applies only to this repository's source code. It doesn't grant any rights to Triplane LLC's trademarks or branding, including the Relay name and the official app icon. The official icon isn't in this repository.

If you fork, redistribute or build on Relay's source code:

- **Use your own branding.** Give any public fork, distributed build, website, package or App Store listing its own name, bundle identifier and icon.
- **Make it clear that your project is unofficial.** Don't use the Relay name, icon or branding in your own project without making it unmistakable that it isn't affiliated with or endorsed by Triplane LLC.

Using the Relay name or branding in a way that suggests official status or affiliation infringes Triplane LLC's trademarks, and we'll take action against any project that presents itself as an official version of Relay when it isn't.

See `TRADEMARKS.md` for the full trademark and branding policy.
