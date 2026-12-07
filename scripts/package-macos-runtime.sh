#!/usr/bin/env bash
# Packages the released CLI, messaging services and Node inside Agent Bridge.app.
# Run after building the MCP server, before the final Developer ID signature.
set -euo pipefail
app="${1:?Pass the built Agent Bridge.app}"
root="$(cd "$(dirname "$0")/.." && pwd)"
resources="$app/Contents/Resources"
runtime="$resources/runtime"
# Resolve Node itself, because a user's PATH may start with a shell shim. Found and fixed by GPT-6.1 Sol.
node_path="${AGENT_BRIDGE_NODE:-$(node -p 'process.execPath')}"
file "$node_path" | grep -q 'Mach-O' || { echo 'The macOS runtime needs a native Node executable.' >&2; exit 1; }
test -f "$root/mcp-server/build/index.js"
test -d "$root/mcp-server/node_modules"
mkdir -p "$runtime/bin" "$runtime/mcp-server" "$resources/bin"
cp "$root/agent-bridge" "$runtime/agent-bridge"
cp "$root/LICENSE" "$root/LICENSING.md" "$runtime/"
ditto "$root/.claude-plugin" "$runtime/.claude-plugin"
for folder in codex-channel openclaw-channel chime scripts lib; do
  ditto "$root/$folder" "$runtime/$folder"
done
for folder in build node_modules .claude-plugin vendor; do
  ditto "$root/mcp-server/$folder" "$runtime/mcp-server/$folder"
done
cp "$root/mcp-server/package.json" "$runtime/mcp-server/package.json"
cat > "$runtime/mcp-server/.mcp.json" <<'MANIFEST'
{
  "mcpServers": {
    "agent-bridge": {
      "command": "${CLAUDE_PLUGIN_ROOT}/../../bin/agent-bridge-mcp",
      "args": [],
      "env": { "AGENT_BRIDGE_PERSONA": "default" }
    }
  }
}
MANIFEST
cp "$node_path" "$runtime/bin/node"
chmod 755 "$runtime/bin/node"
cat > "$resources/bin/agent-bridge" <<'WRAPPER'
#!/bin/bash
# Launch the CLI belonging to this installed app.
set -euo pipefail
resources="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$resources/runtime/bin:$PATH"
export AGENT_BRIDGE_SOURCE_DIR="$resources/runtime"
exec "$resources/runtime/agent-bridge" "$@"
WRAPPER
cat > "$resources/bin/agent-bridge-mcp" <<'WRAPPER'
#!/bin/bash
# Launch the messaging plugin belonging to this installed app.
set -euo pipefail
resources="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$resources/runtime/bin:$PATH"
export AGENT_BRIDGE_SOURCE_DIR="$resources/runtime"
export AGENT_BRIDGE_AUTO_UPDATE_CHECK=0
exec "$resources/runtime/bin/node" "$resources/runtime/mcp-server/build/index.js" "$@"
WRAPPER
chmod +x "$resources/bin/"* "$runtime/bin/node" "$runtime/agent-bridge"
