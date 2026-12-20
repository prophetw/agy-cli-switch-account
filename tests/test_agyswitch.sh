#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

readonly ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SCRIPT="$ROOT_DIR/agyswitch"
readonly AGYS_SCRIPT="$ROOT_DIR/agys"
readonly TEST_ROOT="$(mktemp -d)"
readonly TEST_HOME="$TEST_ROOT/home"
readonly FAKE_BIN="$TEST_ROOT/bin"
readonly CONFIG_DIR="$TEST_HOME/.gemini/antigravity-cli"
readonly PROFILE_DIR="$TEST_HOME/.agy-accounts"
readonly ORIGINAL_PATH="$PATH"
readonly SYSTEM_CP="$(command -v cp)"

cleanup() {
  rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_contains() {
  local value="$1"
  local expected="$2"
  [[ "$value" == *"$expected"* ]] || fail "expected '$value' to contain '$expected'"
}

assert_file_content() {
  local file="$1"
  local expected="$2"
  [[ -f "$file" ]] || fail "missing file: $file"
  [[ "$(<"$file")" == "$expected" ]] || fail "unexpected content in $file"
}

run_cli() {
  HOME="$TEST_HOME" \
  PATH="$FAKE_BIN:$ORIGINAL_PATH" \
  AGY_TEST_REAL_CP="$SYSTEM_CP" \
  "$SCRIPT" "$@"
}

run_agys() {
  HOME="$TEST_HOME" \
  PATH="$FAKE_BIN:$ORIGINAL_PATH" \
  AGY_TEST_REAL_CP="$SYSTEM_CP" \
  "$AGYS_SCRIPT" "$@"
}

mkdir -p -- "$FAKE_BIN" "$CONFIG_DIR/conversations"

cat > "$FAKE_BIN/ps" <<'EOF'
#!/usr/bin/env bash
if [[ "${AGY_TEST_PROCESS_MODE:-clear}" == "running" && ! -f "${AGY_TEST_PROCESS_STOPPED_FILE:-}" ]]; then
  printf '%s\n' '1234 agy agy --dangerously-skip-permissions'
elif [[ "${AGY_TEST_PROCESS_MODE:-clear}" == "unrelated" ]]; then
  printf '%s\n' '5678 bash bash -c echo agy'
fi
EOF
chmod +x "$FAKE_BIN/ps"

cat > "$FAKE_BIN/agy-kill" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "-TERM" || "$1" == "-KILL" ]]; then
  : > "$AGY_TEST_PROCESS_STOPPED_FILE"
  exit 0
fi
exit 1
EOF
chmod +x "$FAKE_BIN/agy-kill"

cat > "$FAKE_BIN/cp" <<'EOF'
#!/usr/bin/env bash
if [[ "${AGY_TEST_COPY_MODE:-clear}" == "fail" ]]; then
  for argument in "$@"; do
    if [[ "$argument" == *'.switch.'* ]]; then
      exit 42
    fi
  done
fi
exec "$AGY_TEST_REAL_CP" "$@"
EOF
chmod +x "$FAKE_BIN/cp"

cat > "$FAKE_BIN/agy" <<'EOF'
#!/usr/bin/env bash
printf 'fake-agy-args=%s\n' "$*"
printf 'fake-storage=%s\n' "${GEMINI_FORCE_FILE_STORAGE:-}"
EOF
chmod +x "$FAKE_BIN/agy"

printf 'token-a' > "$CONFIG_DIR/antigravity-oauth-token"
printf 'installation-a' > "$CONFIG_DIR/installation_id"
printf '{"account":"a"}' > "$CONFIG_DIR/settings.json"
printf 'shared-history' > "$CONFIG_DIR/conversations/history.txt"

run_agys save personal >/dev/null
assert_file_content "$PROFILE_DIR/personal/antigravity-oauth-token" 'token-a'
assert_file_content "$PROFILE_DIR/.current" 'personal'

printf 'token-b' > "$CONFIG_DIR/antigravity-oauth-token"
printf 'installation-b' > "$CONFIG_DIR/installation_id"
printf '{"account":"b"}' > "$CONFIG_DIR/settings.json"
mkdir -p -- "$CONFIG_DIR/updater"
printf 'updater-b' > "$CONFIG_DIR/updater/state"
run_agys save work >/dev/null

mkdir -p -- "$PROFILE_DIR/broken/antigravity-oauth-token"

list_output="$(run_agys list)"
assert_contains "$list_output" '可切换账号：'
assert_contains "$list_output" '切换账号：agys <账号名>'
assert_contains "$list_output" '* work'
assert_contains "$list_output" '  personal'
[[ "$list_output" != *broken* ]] || fail 'list showed an invalid account snapshot'
assert_contains "$(run_agys current)" '当前账号: work'

# Switching refreshes the active profile first, then restores only private items.
run_agys personal >/dev/null
assert_file_content "$CONFIG_DIR/antigravity-oauth-token" 'token-a'
assert_file_content "$CONFIG_DIR/conversations/history.txt" 'shared-history'
[[ ! -e "$CONFIG_DIR/updater" ]] || fail 'stale private directory was not cleared'

printf 'token-a-refreshed' > "$CONFIG_DIR/antigravity-oauth-token"
run_agys work >/dev/null
assert_file_content "$PROFILE_DIR/personal/antigravity-oauth-token" 'token-a-refreshed'
assert_file_content "$CONFIG_DIR/antigravity-oauth-token" 'token-b'
assert_file_content "$CONFIG_DIR/updater/state" 'updater-b'

# A failed target copy must restore both the live files and the active marker.
if AGY_TEST_COPY_MODE=fail run_agys personal >/dev/null 2>&1; then
  fail 'switch succeeded after injected copy failure'
fi
assert_file_content "$CONFIG_DIR/antigravity-oauth-token" 'token-b'
assert_file_content "$PROFILE_DIR/.current" 'work'
if compgen -G "$PROFILE_DIR/.live-backup.*" >/dev/null; then
  fail 'failed switch left a live backup after successful recovery'
fi

if AGY_TEST_PROCESS_MODE=running run_agys personal >"$TEST_ROOT/process-error" 2>&1; then
  fail 'switch succeeded while agy was running'
fi
assert_contains "$(<"$TEST_ROOT/process-error")" '正在运行的 agy'
assert_contains "$(<"$TEST_ROOT/process-error")" 'agys killall'
assert_file_content "$CONFIG_DIR/antigravity-oauth-token" 'token-b'

process_stopped="$TEST_ROOT/process-stopped"
killall_output="$(
  AGY_TEST_PROCESS_MODE=running \
  AGY_TEST_PROCESS_STOPPED_FILE="$process_stopped" \
  AGY_KILL_COMMAND="$FAKE_BIN/agy-kill" \
  run_agys killall
)"
assert_contains "$killall_output" '已终止'
[[ -f "$process_stopped" ]] || fail 'killall did not terminate agy'

unrelated_stopped="$TEST_ROOT/unrelated-stopped"
unrelated_output="$(
  AGY_TEST_PROCESS_MODE=unrelated \
  AGY_TEST_PROCESS_STOPPED_FILE="$unrelated_stopped" \
  AGY_KILL_COMMAND="$FAKE_BIN/agy-kill" \
  run_agys killall
)"
assert_contains "$unrelated_output" '没有正在运行的 agy 进程'
[[ ! -e "$unrelated_stopped" ]] || fail 'killall matched an unrelated process'

run_output="$(run_agys run personal -- hello world)"
assert_contains "$run_output" 'fake-agy-args=hello world'
assert_contains "$run_output" 'fake-storage=true'

if run_agys switch '../outside' >/dev/null 2>&1; then
  fail 'path traversal account name was accepted'
fi

mv -- "$CONFIG_DIR/antigravity-oauth-token" "$TEST_ROOT/token-backup"
if missing_token_output="$(run_agys save missing-token 2>&1)"; then
  fail 'save succeeded without an OAuth token'
fi
assert_contains "$missing_token_output" '缺少 OAuth token'
mv -- "$TEST_ROOT/token-backup" "$CONFIG_DIR/antigravity-oauth-token"

mkdir -p -- "$PROFILE_DIR/bad/antigravity-oauth-token"
if invalid_token_output="$(run_agys switch bad 2>&1)"; then
  fail 'switch accepted a directory as an OAuth token'
fi
assert_contains "$invalid_token_output" '缺少 OAuth token'

# agy >= 1.6 unified sign-in stores its token in antigravity-oauth-token-unified,
# alongside a session flag and a per-user credential scope outside CONFIG_DIR.
rm -f -- "$CONFIG_DIR/antigravity-oauth-token"
printf 'unified-token' > "$CONFIG_DIR/antigravity-oauth-token-unified"
: > "$CONFIG_DIR/antigravity-oauth-token-unified-session"
mkdir -p -- "$TEST_HOME/.config/antigravity"
printf 'scope-unified' > "$TEST_HOME/.config/antigravity/credential-user-scope"

run_agys save unified >/dev/null
assert_file_content "$PROFILE_DIR/unified/antigravity-oauth-token-unified" 'unified-token'
[[ -f "$PROFILE_DIR/unified/antigravity-oauth-token-unified-session" ]] || fail 'unified session flag was not saved'
assert_file_content "$PROFILE_DIR/unified/credential-user-scope" 'scope-unified'
assert_contains "$(run_agys list)" '* unified'

printf 'unified-token-refreshed' > "$CONFIG_DIR/antigravity-oauth-token-unified"
printf 'scope-unified-refreshed' > "$TEST_HOME/.config/antigravity/credential-user-scope"

run_agys personal >/dev/null
assert_file_content "$PROFILE_DIR/unified/antigravity-oauth-token-unified" 'unified-token-refreshed'
assert_file_content "$PROFILE_DIR/unified/credential-user-scope" 'scope-unified-refreshed'
assert_file_content "$CONFIG_DIR/antigravity-oauth-token" 'token-a-refreshed'
[[ ! -e "$CONFIG_DIR/antigravity-oauth-token-unified" ]] || fail 'switching to a legacy account left the unified token behind'
[[ ! -e "$CONFIG_DIR/antigravity-oauth-token-unified-session" ]] || fail 'switching to a legacy account left the unified session flag behind'
[[ ! -e "$TEST_HOME/.config/antigravity/credential-user-scope" ]] || fail 'switching to a legacy account left the credential scope behind'

run_agys unified >/dev/null
assert_file_content "$CONFIG_DIR/antigravity-oauth-token-unified" 'unified-token-refreshed'
[[ ! -e "$CONFIG_DIR/antigravity-oauth-token" ]] || fail 'switching to a unified account left the legacy token behind'
[[ -f "$CONFIG_DIR/antigravity-oauth-token-unified-session" ]] || fail 'unified session flag was not restored'
assert_file_content "$TEST_HOME/.config/antigravity/credential-user-scope" 'scope-unified-refreshed'

rm -f -- "$CONFIG_DIR/antigravity-oauth-token" "$CONFIG_DIR/antigravity-oauth-token-unified" \
  "$CONFIG_DIR/antigravity-oauth-token-unified-session"
: > "$CONFIG_DIR/antigravity-oauth-token-unified"
if empty_unified_output="$(run_agys save empty-unified 2>&1)"; then
  fail 'save succeeded with an empty unified OAuth token'
fi
assert_contains "$empty_unified_output" '缺少 OAuth token'

printf 'PASS: agyswitch integration tests\n'
