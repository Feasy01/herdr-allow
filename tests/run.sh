#!/usr/bin/env bash
# Test harness for copy-allowed.sh. Builds throwaway git repos (with a space in
# the path on purpose) and exercises every invocation mode of the script.
set -u

SCRIPT="$(cd -- "$(dirname -- "$0")/.." && pwd)/copy-allowed.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/herdr allow test.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { # <description> <command...>
    local desc="$1"
    shift
    if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}
check_not() {
    local desc="$1"
    shift
    if "$@" >/dev/null 2>&1; then bad "$desc"; else ok "$desc"; fi
}

git_q() { git -C "$1" "${@:2}" >/dev/null 2>&1 || { echo "git failed: $*" >&2; exit 1; }; }

# --- fixture: main repo with tracked + gitignored files ----------------------
MAIN="$WORK/repo"
mkdir -p "$MAIN"
git_q "$MAIN" init -q
git_q "$MAIN" config user.email t@example.invalid
git_q "$MAIN" config user.name t
mkdir -p "$MAIN/secrets" "$MAIN/config"
printf 'tracked\n' >"$MAIN/README.md"
printf '.env*\nsecrets/\nconfig/local.settings.json\n' >"$MAIN/.gitignore"
printf 'SECRET=main\n' >"$MAIN/.env"
printf 'LOCAL=1\n' >"$MAIN/.env.local"
printf 'pem\n' >"$MAIN/secrets/key.pem"
chmod 600 "$MAIN/secrets/key.pem"
ln -s .env "$MAIN/secrets/env-link"
printf '{"local":true}\n' >"$MAIN/config/local.settings.json"
cat >"$MAIN/.herdr-allow" <<'EOF'
# comment line

.env
.env.*
secrets/
config/local.settings.json
does-not-exist.txt
../escape.txt
/etc/passwd
~/.ssh/id_rsa
foo/../../escape2.txt
EOF
git_q "$MAIN" add -A
git_q "$MAIN" commit -qm initial

WT="$WORK/wt/feature one"
git_q "$MAIN" worktree add -q -b "worktree/test" "$WT" HEAD

event_json() { # $1 = repo_root ("" to omit), $2 = worktree path
    local wt_info=""
    [ -n "$1" ] && wt_info=',"worktree":{"repo_key":"k","repo_name":"repo","repo_root":"'"$1"'","checkout_path":"'"$2"'","is_linked_worktree":true}'
    printf '{"event":"worktree_created","data":{"type":"worktree_created","workspace":{"workspace_id":"ws-2","number":2,"label":"repo","focused":true,"pane_count":1,"tab_count":1,"active_tab_id":"ws-2:t1","agent_status":"idle"%s},"worktree":{"path":"%s","branch":"worktree/test","is_bare":false,"is_detached":false,"is_prunable":false,"is_linked_worktree":true,"label":"repo"}}}' "$wt_info" "$2"
}

echo "== event mode =="
out="$(HERDR_PLUGIN_EVENT_JSON="$(event_json "$MAIN" "$WT")" bash "$SCRIPT" 2>&1)"
status=$?
check "exits 0" test "$status" -eq 0
check ".env copied" test -f "$WT/.env"
check ".env.local copied via glob" test -f "$WT/.env.local"
check "secrets/ dir copied recursively" test -f "$WT/secrets/key.pem"
check "symlink copied as symlink" test -L "$WT/secrets/env-link"
check "nested config file copied" test -f "$WT/config/local.settings.json"
check "key.pem keeps 600 perms" test "$(stat -c %a "$WT/secrets/key.pem" 2>/dev/null || stat -f %Lp "$WT/secrets/key.pem")" = "600"
check_not "escape entry not copied" test -e "$WORK/escape.txt"
check_not "escape2 entry not copied" test -e "$WORK/escape2.txt"
check "warns about absolute entry" grep -q 'ignoring absolute path entry: /etc/passwd' <<<"$out"
check "warns about ~ entry" grep -q 'ignoring absolute path entry: ~/.ssh/id_rsa' <<<"$out"
check "warns about .. entries" grep -q 'ignoring path-escaping entry: ../escape.txt' <<<"$out"
check "notes missing pattern" grep -q "no match for 'does-not-exist.txt'" <<<"$out"
check "reports copies" grep -q 'copied 5, skipped 0 existing, failed 0' <<<"$out"

echo "== idempotent second run (no overwrite) =="
printf 'SECRET=changed\n' >"$MAIN/.env"
out="$(HERDR_PLUGIN_EVENT_JSON="$(event_json "$MAIN" "$WT")" bash "$SCRIPT" 2>&1)"
check "existing .env not overwritten" grep -q 'SECRET=main' "$WT/.env"
check "reports skips" grep -q 'copied 0, skipped 5 existing, failed 0' <<<"$out"

echo "== overwrite via env =="
HERDR_PLUGIN_EVENT_JSON="$(event_json "$MAIN" "$WT")" HERDR_ALLOW_OVERWRITE=1 bash "$SCRIPT" >/dev/null 2>&1
check ".env overwritten with env flag" grep -q 'SECRET=changed' "$WT/.env"

echo "== overwrite via config dir =="
printf 'SECRET=via-config\n' >"$MAIN/.env"
CFG="$WORK/plugin-config"
mkdir -p "$CFG"
printf 'overwrite = true\n' >"$CFG/config"
HERDR_PLUGIN_EVENT_JSON="$(event_json "$MAIN" "$WT")" HERDR_PLUGIN_CONFIG_DIR="$CFG" bash "$SCRIPT" >/dev/null 2>&1
check ".env overwritten with config file" grep -q 'SECRET=via-config' "$WT/.env"

echo "== fallback: event without repo_root uses git main worktree =="
WT2="$WORK/wt/feature two"
git_q "$MAIN" worktree add -q -b "worktree/test2" "$WT2" HEAD
HERDR_PLUGIN_EVENT_JSON="$(event_json "" "$WT2")" bash "$SCRIPT" >/dev/null 2>&1
check "fallback copied .env" test -f "$WT2/.env"

echo "== context mode (manual action) =="
WT3="$WORK/wt/feature three"
git_q "$MAIN" worktree add -q -b "worktree/test3" "$WT3" HEAD
ctx='{"workspace_id":"ws-3","worktree":{"repo_key":"k","repo_name":"repo","repo_root":"'"$MAIN"'","checkout_path":"'"$WT3"'","is_linked_worktree":true},"invocation_source":"api"}'
HERDR_PLUGIN_CONTEXT_JSON="$ctx" bash "$SCRIPT" >/dev/null 2>&1
check "context mode copied .env" test -f "$WT3/.env"

echo "== direct argument mode =="
WT4="$WORK/wt/feature four"
git_q "$MAIN" worktree add -q -b "worktree/test4" "$WT4" HEAD
bash "$SCRIPT" "$WT4" "$MAIN" >/dev/null 2>&1
check "arg mode copied .env" test -f "$WT4/.env"

echo "== no .herdr-allow: clean no-op =="
MAIN2="$WORK/repo2"
mkdir -p "$MAIN2"
git_q "$MAIN2" init -q
git_q "$MAIN2" config user.email t@example.invalid
git_q "$MAIN2" config user.name t
printf 'x\n' >"$MAIN2/a.txt"
git_q "$MAIN2" add -A
git_q "$MAIN2" commit -qm initial
WT5="$WORK/wt/plain"
git_q "$MAIN2" worktree add -q -b "worktree/plain" "$WT5" HEAD
out="$(bash "$SCRIPT" "$WT5" "$MAIN2" 2>&1)"
status=$?
check "no allow-file exits 0" test "$status" -eq 0
check "no allow-file logs no-op" grep -q 'nothing to copy' <<<"$out"

echo "== self-copy guard: main checkout as target =="
out="$(bash "$SCRIPT" "$MAIN" "$MAIN" 2>&1)"
status=$?
check "self target exits 0" test "$status" -eq 0
check "self target is a no-op" grep -q 'nothing to copy' <<<"$out"

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
