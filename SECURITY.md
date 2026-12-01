# Security

Please report vulnerabilities privately through GitHub's private vulnerability reporting: open the repository's **Security** tab and choose **Report a vulnerability**. Don't open a public issue for a security problem.

Include what you found, how to reproduce it, and the version or commit you tested.

## In scope

- How credentials are stored and redacted: the Keychain, the local secret store and sealed history, and what reaches generated code, the MCP server and the Agent.
- The local MCP server: its bearer token, what its tools can read and change, and the workspace scope it enforces.
- The Agent: tool approvals, credential and host checks, and what a tool result can make it do.
- Request scripts and code generators: the JavaScriptCore sandbox, script approval, and runaway limits.
- Certificate handling: trust anchors, client certificates and turning verification off.
- Reading workspace folders and imported files.

Reports about third-party services the app connects to (AI providers, the docs search server) belong with those services.
