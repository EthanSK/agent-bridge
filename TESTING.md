# Testing Agent Bridge

Each component has its own hermetic suite. They use stubs, temporary homes or fake transports, so none needs a paired machine, SSH access or a running bridge.

## Automated checks

Run the suite for each component you changed. Also run the other suites when a change crosses components (shared modules, CLI config or paths, install/update, packaging) or before a release.

| Component | Command, from the repository root | Notes |
|---|---|---|
| MCP server, `mcp-server/` | `cd mcp-server && npm test` | Builds first. Tests import `build/`, so for a focused run use `npm run build`, then `node --test test/<name>.test.mjs`. |
| Codex channel, `codex-channel/` | `cd codex-channel && npm test` | Includes the vendored-module parity test. |
| OpenClaw channel, `openclaw-channel/` | `node --test openclaw-channel/test/*.test.js` | There is no npm test script. |
| Chime service, `chime/` | `node --test chime/test/*.test.mjs` | `chime/e2e/audible-demo.mjs` is a manual demo, not part of the automated checks. |
| Bash CLI, `agent-bridge` | `bash test/cli-<name>.sh` | Each script puts stub commands such as `ssh` on `PATH` and uses a temporary home. |
| Native macOS app, `menu-bar/` | `bash scripts/build-menu-bar.sh ./build.noindex/menu-bar` | Run the synthetic checks in `menu-bar/Tests/` with the compile commands in their headers. Check the signed app's menu and window separately. |
| Skill update state | `python3 tests/test_public_update_state.py` | |

After changing a shared `openclaw-channel` module that `codex-channel` vendors, run `node scripts/sync-codex-vendor.mjs` (or `--check` to only compare), then the Codex channel tests. The MCP server's `npm run build` runs that sync automatically.

## Manual checks and live boundaries

- On a machine that runs the bridge from this checkout, editing the CLI or rebuilding `mcp-server/build` changes what the live bridge loads. Running processes keep their old code until restarted. Read [docs/operations.md](docs/operations.md) for what needs a restart, and do not restart Claude Code, OpenClaw or the chime daemon just to test unless the task authorizes it.
- Do not send real messages, notifications or remote commands to paired machines unless the task calls for it. Prefer same-machine targets and the stubbed tests above.
- For a short manual check of an authorized live change, confirm the effect in the unified event log described in [AGENTS.md](AGENTS.md#debugging-agent-bridge-read-this-first), following one message by its `msg_id` where relevant.
- For changes to long-running parts (watchers, leases, heartbeats, the chime daemon or periodic updates), check that exactly one instance holds the lease afterwards and that nothing keeps spawning or logging repeatedly. The chime steps are under “Stale chime daemon” in [AGENTS.md](AGENTS.md).

Report which suites ran, what was checked live, and which harnesses or paired machines were not exercised.

## Packaged macOS release

After `npm ci --prefix mcp-server && npm run build --prefix mcp-server`, build
with `AGENT_BRIDGE_SPARKLE_DIR` pointing at the official Sparkle 2.10.1 SDK,
then run `bash scripts/package-macos-runtime.sh <built-app>` and
`node scripts/check-macos-package.mjs <built-app>`. The package check uses a
temporary home, no system Node on PATH and an MCP initialization request. It
must prove both bundled CLI and messaging versions match before signing.
No live pairing, message delivery or service restart is involved.

The macOS release workflow uses the generated `scripts/prepare-hosted-signing.sh`.
Its canonical source and hash are recorded in that file. Release credentials
are repository Actions secrets, never files in this checkout. The release
must pass Developer ID verification, Apple notarization, stapling and Sparkle
archive signing. Verify the public ZIP and feed before installing it; a local
build is not a qualified published update.
