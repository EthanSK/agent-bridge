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

cat >"$TMP/bin/sudo" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SETUP_FIXTURE/admin-actions"
case "$*" in
  "systemsetup -getremotelogin") printf 'Remote Login: %s\n' "${FIXTURE_REMOTE_LOGIN:-On}" ;;
  "systemsetup -setremotelogin on") exit 0 ;;
  *) exit 97 ;;
esac
STUB

cat >"$TMP/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
test "$1" = is-active
STUB

cat >"$TMP/bin/ssh-keygen" <<'STUB'
#!/usr/bin/env bash
# The setup check ran before key generation. Stop before printing a pairing
# screen or querying a public IP.
exit 42
STUB
chmod +x "$TMP/bin/"*

check_setup() {
  local expected="$1" rc=0
  cp "$TMP/config" "$TMP/prior-config"
  : >"$TMP/admin-actions"
  "$ROOT/agent-bridge" setup --name TestFixture >"$TMP/output" 2>&1 || rc=$?
  if [ "${FIXTURE_OS:-Darwin}" = Darwin ]; then
    printf "%s\n" "systemsetup -getremotelogin" >"$TMP/expected-actions"
    if [ "${FIXTURE_REMOTE_LOGIN:-On}" = Off ]; then
      printf "%s\n" "systemsetup -setremotelogin on" >>"$TMP/expected-actions"
    fi
    cmp "$TMP/expected-actions" "$TMP/admin-actions"
  else
    test ! -s "$TMP/admin-actions"
  fi
  test "$rc" -eq 42
  grep -F "$expected" "$TMP/output" >/dev/null
  cmp "$TMP/config" "$TMP/prior-config"
  test ! -e "$HOME/.ssh/authorized_keys"
}

printf '%s\n' 'PubkeyAuthentication yes' 'PasswordAuthentication yes' 'KbdInteractiveAuthentication yes' > "$TMP/config"
check_setup 'This SSH server allows password sign-in.'
FIXTURE_REMOTE_LOGIN=Off check_setup 'This SSH server allows password sign-in.'
grep -F 'Remote Login enabled.' "$TMP/output" >/dev/null

printf '%s\n' 'pubkeyauthentication yes' 'passwordauthentication no' 'kbdinteractiveauthentication yes' > "$TMP/config"
FIXTURE_OS=Linux check_setup 'This SSH server allows password sign-in.'

printf '%s\n' 'PubkeyAuthentication yes' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' > "$TMP/config"
check_setup 'SSH server defaults allow keys and disable password sign-in.'

printf '%s\n' 'PubkeyAuthentication no' 'PasswordAuthentication yes' 'KbdInteractiveAuthentication no' > "$TMP/config"
check_setup 'SSH key sign-in is off.'
grep -F 'This SSH server allows password sign-in.' "$TMP/output" >/dev/null

: >"$TMP/config"
check_setup 'Could not verify SSH server settings.'

# Pairing into the same existing fixture continues after the advisory.
printf '%s\n' 'pubkeyauthentication yes' 'passwordauthentication yes' 'kbdinteractiveauthentication yes' > "$TMP/config"
touch "$TMP/test-key"
pair_args=(--name RemoteFixture --host 192.0.2.10 --user fixture)
pair_args+=(--key "$TMP/test-key" --token fixture --pubkey 'ssh-ed25519 TEST_FIXTURE_ONLY fixture')
"$ROOT/agent-bridge" pair "${pair_args[@]}" >"$TMP/pair-output"
grep -F 'Paired with "RemoteFixture"' "$TMP/pair-output" >/dev/null
grep -F 'ssh-ed25519 TEST_FIXTURE_ONLY fixture' "$HOME/.ssh/authorized_keys" >/dev/null
