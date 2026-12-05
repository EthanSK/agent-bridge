#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP"
export AGENT_BRIDGE_HOME="$TMP/.agent-bridge"
export PATH="$TMP/bin:$PATH"
export SETUP_FIXTURE="$TMP"
mkdir -p "$TMP/bin"

cat >"$TMP/bin/uname" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${FIXTURE_OS:-Darwin}"
STUB

cat >"$TMP/bin/sshd" <<'STUB'
#!/usr/bin/env bash
cat "$SETUP_FIXTURE/config"
STUB

for name in sudo systemsetup systemctl launchctl; do
  cat >"$TMP/bin/$name" <<'STUB'
#!/usr/bin/env bash
touch "$SETUP_FIXTURE/server-control-called"
exit 97
STUB
done

cat >"$TMP/bin/ssh-keygen" <<'STUB'
#!/usr/bin/env bash
# The setup check ran before key generation. Stop before printing a pairing
# screen or querying a public IP.
exit 42
STUB
chmod +x "$TMP/bin/"*

check_setup() {
  local expected="$1" rc=0
  "$ROOT/agent-bridge" setup --name TestFixture >"$TMP/output" 2>&1 || rc=$?
  test "$rc" -eq 42
  grep -F "$expected" "$TMP/output" >/dev/null
  test ! -e "$TMP/server-control-called"
  test ! -e "$HOME/.ssh/authorized_keys"
}

printf '%s\n' 'PubkeyAuthentication yes' 'PasswordAuthentication yes' 'KbdInteractiveAuthentication yes' > "$TMP/config"
check_setup 'This SSH server allows password sign-in.'
grep -F 'Enable Remote Login in System Settings' "$TMP/output" >/dev/null

printf '%s\n' 'pubkeyauthentication yes' 'passwordauthentication no' 'kbdinteractiveauthentication yes' > "$TMP/config"
FIXTURE_OS=Linux check_setup 'This SSH server allows password sign-in.'

printf '%s\n' 'PubkeyAuthentication yes' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' > "$TMP/config"
check_setup 'SSH server defaults allow keys and disable password sign-in.'

printf '%s\n' 'PubkeyAuthentication no' 'PasswordAuthentication yes' 'KbdInteractiveAuthentication no' > "$TMP/config"
check_setup 'SSH key sign-in is off.'
grep -F 'This SSH server allows password sign-in.' "$TMP/output" >/dev/null

: >"$TMP/config"
check_setup 'Could not verify SSH server settings.'
