# 0004 — Local MCP server: a read-only stdio helper, off until the user turns it on

- Status: Accepted
- Date: 2026-12-08
- Issue: #230

## Context
The owner wants an MCP client they run (Claude Desktop, Claude Code) to answer questions such as "what did I work on yesterday?" from Unreality's stored data. Unreality has no such interface: data leaves only through the export (#162) and the summaries sent to the Claude API (#34).

This touches the privacy promise (docs/PRIVACY.md, What leaves the device). An MCP server only hands text to a local client, but the client then sends that text to its model provider (for Claude Desktop and Claude Code, Anthropic, under the user's own account terms), and it may keep it in its conversation history. So whatever a tool returns should be treated as leaving the device.

Facts checked on 2026-12-08 (modelcontextprotocol/modelcontextprotocol on GitHub, `docs/specification/2026-07-28/changelog.mdx`; modelcontextprotocol.io was not reachable from the build environment): the current revision is **2026-07-28**. It removes the `initialize` handshake (each request carries its protocol version and client capabilities in `_meta`), adds a required `server/discover` method, removes `ping`, requires `resultType` on every result and `ttlMs`/`cacheScope` on `server/discover` and `tools/list` results, and allocates `-32022` to `UnsupportedProtocolVersion`. The previous revision, **2025-11-25**, still uses `initialize`/`notifications/initialized`. Clients in use today speak one or the other, so the server answers both. stdio carries newline-delimited JSON-RPC 2.0 messages on stdin/stdout; stderr is for logs.

Options considered:

| Option | What it takes | Trade-offs |
|---|---|---|
| **stdio helper executable, hand-written protocol** | A small `unreality-mcp` executable inside the app bundle that the client launches; JSON-RPC and the few MCP methods written in `UnrealityCore` on Foundation's `JSONSerialization`/`Codable` | No listener, no port, no dependency; the client owns the process lifetime. We implement and keep up with the spec ourselves, but a read-only tools server uses a small, stable slice of it (discovery or initialize, `tools/list`, `tools/call`). |
| stdio helper with the official MCP Swift SDK | Same helper, protocol from `modelcontextprotocol/swift-sdk` | Less protocol code, but a second runtime dependency with its own transitive packages (logging, system, and HTTP pieces we would not use), each needing this ADR's review, health checks and pinning. Its support for the 2026-07-28 revision would have to be checked first. |
| Streamable HTTP on localhost, served by the app | An HTTP listener in Unreality | Any local process (and any web page, through DNS rebinding, if `Origin` checks slip) can reach it while the app runs; needs auth tokens and a listener in the capture process. Rejected. |
| Unix domain socket served by the app | A socket in the data folder plus a stdio shim | Keeps reads in the app, but adds a long-lived listener to the capture process and a second component anyway. No benefit over reading the database directly, since any same-user process can already read it (see below). |

## Decision
Ship a **read-only stdio helper**, `unreality-mcp`, with the protocol written in `UnrealityCore` and **no new dependency**.

1. **Process and transport.** The executable is built as a SwiftPM executable target (`UnrealityMCP`) and embedded at `Unreality.app/Contents/Helpers/unreality-mcp`. The MCP client starts it and talks over stdin/stdout only. It opens no socket and no network connection of any kind, and it imports no networking API. It exits when stdin closes. It runs as the user, outside the app process, so it works whether or not Unreality is running. Release signing already signs executables under `Contents/Helpers` with the hardened runtime and **without** the app's entitlements (scripts/release/build-release.sh), so the helper has no camera or Apple Events entitlement.
2. **Protocol versions.** The server answers `server/discover` and stateless requests carrying `io.modelcontextprotocol/protocolVersion` = `2026-07-28` in `_meta`, and the `initialize` handshake for `2025-11-25` and `2025-06-18`. Any other requested version gets `UnsupportedProtocolVersion` (2026-07-28) or the server's latest version in the `initialize` reply (earlier revisions), as each revision requires. Only the `tools` capability is offered. No resources, prompts, sampling, roots, logging notifications, subscriptions or tasks. Tools are listed in a fixed order. Protocol code is pure logic in `UnrealityCore/MCP` with unit tests for both revisions; the executable only moves lines between stdin, the core and stdout.
3. **Read-only access.** The helper opens `unreality.sqlite` through a new read-only `DatabaseManager` entry point: it never creates the folder or file, never runs migrations, never changes file modes and opens SQLite read-only. It refuses to serve (a tool error, not a crash) if the file is missing or its applied migrations are not a subset of the ones the helper knows, so an older helper never misreads a newer schema. Each tool call opens the database, reads in one short snapshot and closes it again, so the helper does not hold a read that blocks retention's and delete-all's `wal_checkpoint(TRUNCATE)` (docs/PRIVACY.md, Storage). Blocking work goes through `BlockingWork.run`. There are no write tools.
4. **Off by default, checked on every call.** A new setting, `settings_mcpServerEnabled` (default off; the tier switches in item 6 sit under it), switched on in Settings by the user. The helper reads it from the app's defaults domain at every `tools/call`. Off, every call returns a tool error saying the server is turned off in Unreality's Settings, and reads nothing. Settings shows the helper's path and the snippet to paste into Claude Desktop's or Claude Code's MCP configuration. Unreality never edits another app's configuration.
5. **Current privacy rules on every call.** Like the hourly summaries (docs/PRIVACY.md, Hourly summaries), each call re-reads the blocklist and the per-browser URL settings and drops spans of apps and sites excluded now, Unreality's own activity and apps without a bundle ID. It also applies the content window (`settings_contentRetentionDays`) as a cut-off, so nothing older than retention would keep is returned even if a retention run is late. Stored hourly and day summaries are returned as stored, matching decision D1 for the daily rollup (#179).
6. **What is exposed, in three tiers (owner's decision on #230, 2026-12-08).** Each tier has its own switch under the main one, all off by default. Every tool is always listed (so the list does not change under a client's cache); a call to a tool whose switch is off returns a tool error naming the switch, and each call checks the switches again.
   - **Summaries and totals** (on with the main switch): hourly and day summaries, and app, site-host and project time totals with idle time.
   - **Titles and site addresses** (`settings_mcpTitlesEnabled`): window titles and the stored, already redacted URLs (no query, fragment or credentials) of each span, re-checked against the current rules.
   - **Screen text** (`settings_mcpScreenTextEnabled`): OCR text of kept screenshots, as stored (it passed the secrets filter in force when stored, #109), returned only where the frontmost app's span at that moment passes the current rules, the same fail-closed rule as the hourly summaries. This is the most revealing tier: anything that was on screen, including other apps' notification previews; the switch says so.

   Never exposed by any tier: screenshots, thumbnails, full-size images, camera data and individual presence checks.
7. **Bounded answers.** Every tool takes a date range limited to the content window and at most 31 days per call, and caps the size of its result (summary text per day, number of rows), saying when it truncated. Errors name the step only, never stored values, matching the storage layer's rule.
8. **Logs.** The helper writes nothing to stdout except protocol messages and logs only step names to stderr and the unified log, never arguments or results.

### Access control
This is not a new security boundary. The database is owner-only, and the app is not sandboxed, so any process running as the user can already read it (docs/PRIVACY.md, Storage). The helper gives a convenient, filtered view to a client the user configured. The switch expresses the user's intent and stops the helper from serving, but a same-user process could still read the file directly, as it can today. PRIVACY.md says so.

## Consequences
- A second executable ships in the bundle. It is built in CI with the package (`swift build`) and embedded by `project.yml`.
- What the client receives leaves Unreality's protection: retention and delete-all cannot reach copies in the client's history or at its model provider. Settings and PRIVACY.md say this next to the switch.
- Turning the switch off stops future reads; it does not recall answers already given.
- We track the MCP spec ourselves. A new revision that changes the methods we use needs a code change; until then clients that speak only the new revision get `UnsupportedProtocolVersion`.
- Manual checks (Claude Desktop and Claude Code connecting, switch off, excluded app hidden, helper never listening on a port) go on a `needs-manual-test` issue.

## Revisit if
The official Swift SDK covers both revisions with few dependencies, the app becomes sandboxed (the helper would then need an app group or XPC), or the owner wants write tools (for example editing projects), which would need a new ADR.
