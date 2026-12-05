#!/usr/bin/env bash
# Verify the menu's device snapshot against isolated pairings and a stub SSH client.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/.agent-bridge" "$fixture/bin"
export AGENT_BRIDGE_HOME="$fixture/.agent-bridge"
export AGENT_BRIDGE_MACHINE_NAME='This "Mac"'
export PATH="$fixture/bin:$PATH"

cat > "$AGENT_BRIDGE_HOME/config" <<'CONFIG'
[Paired "Mac"]
host=offline.invalid
internet_host=reachable.invalid
internet_port=2222
user=private-user
[Desktop]
host=offline.invalid
user=private-user
[Peer\ with error]
host=error.invalid
user=private-user
CONFIG

cat > "$fixture/bin/ssh" <<'SSH'
#!/usr/bin/env bash
case " $* " in
  *' BatchMode=yes '*) ;;
  *) exit 2 ;;
esac
case " $* " in
  *' -p 2222 '*'private-user@reachable.invalid echo ok '*) exit 0 ;;
  *'private-user@offline.invalid echo ok '*) exit 255 ;;
  *) exit 2 ;;
esac
SSH
chmod +x "$fixture/bin/ssh"

snapshot="$("$repo/agent-bridge" status --json)"
jq -e '
  .localName == "This \"Mac\"" and
  [.devices[] | [.name, .reachability, .transport]] == [
    ["Paired \"Mac\"", "reachable", "internet"],
    ["Desktop", "unreachable", "lan"],
    ["Peer\\ with error", "error", "lan"]
  ] and
  (.devices[0].latencyMs | type == "number" and . >= 0) and
  .devices[1].latencyMs == null and .devices[2].latencyMs == null and
  all(.devices[]; keys == ["latencyMs", "name", "reachability", "transport"])
' <<< "$snapshot" >/dev/null
[ ! -e "$AGENT_BRIDGE_HOME/logs" ]
[ ! -e "$AGENT_BRIDGE_HOME/path-cache.json" ]

"$repo/agent-bridge" status --json local | jq -e '.devices == []' >/dev/null
"$repo/agent-bridge" status --json desktop | jq -e '.devices | map(.name) == ["Desktop"]' >/dev/null
if "$repo/agent-bridge" status --json 'unknown machine' > "$fixture/invalid.out" 2>/dev/null; then
  printf 'An unknown machine unexpectedly produced a status snapshot.\n' >&2
  exit 1
fi
[ ! -s "$fixture/invalid.out" ]
printf 'Device status JSON passed.\n'
