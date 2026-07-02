#!/usr/bin/env bash
# herdr-allow: copy files listed in .herdr-allow from the source checkout into
# a worktree, including files git ignores (.env, secrets, local configs).
#
# Herdr invokes this script three ways:
#   - [[events]] hook for worktree.created / worktree.opened
#     (payload in HERDR_PLUGIN_EVENT_JSON)
#   - the manual "copy" action inside a worktree workspace
#     (payload in HERDR_PLUGIN_CONTEXT_JSON)
#   - directly, for testing: copy-allowed.sh <worktree-path> [<source-root>]
set -u

ALLOW_FILE_NAME=".herdr-allow"

log() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# json_get <json> <dotted.path> — print a string value, empty if absent.
json_get() {
    local json="$1" path="$2"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$json" | jq -r ".${path} // empty" 2>/dev/null
    elif command -v python3 >/dev/null 2>&1; then
        HA_PATH="$path" python3 -c '
import json, os, sys
try:
    node = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for key in os.environ["HA_PATH"].split("."):
    if isinstance(node, dict) and key in node:
        node = node[key]
    else:
        sys.exit(0)
if isinstance(node, str):
    sys.stdout.write(node)
' <<<"$json"
    else
        die "neither jq nor python3 is available; install one to use herdr-allow"
    fi
}

canon_dir() { (cd -- "$1" 2>/dev/null && pwd -P); }

# First entry of `git worktree list` is always the main checkout (or bare repo).
main_worktree_root() {
    git -C "$1" worktree list --porcelain 2>/dev/null \
        | awk '/^worktree /{sub(/^worktree /, ""); print; exit}'
}

# --- resolve the target worktree and the source checkout -------------------

WORKTREE="" SRC_ROOT=""
if [ -n "${1:-}" ]; then
    WORKTREE="$1" SRC_ROOT="${2:-}"
elif [ -n "${HERDR_PLUGIN_EVENT_JSON:-}" ]; then
    WORKTREE="$(json_get "$HERDR_PLUGIN_EVENT_JSON" 'data.worktree.path')"
    SRC_ROOT="$(json_get "$HERDR_PLUGIN_EVENT_JSON" 'data.workspace.worktree.repo_root')"
elif [ -n "${HERDR_PLUGIN_CONTEXT_JSON:-}" ]; then
    WORKTREE="$(json_get "$HERDR_PLUGIN_CONTEXT_JSON" 'worktree.checkout_path')"
    SRC_ROOT="$(json_get "$HERDR_PLUGIN_CONTEXT_JSON" 'worktree.repo_root')"
fi

[ -n "$WORKTREE" ] || die "could not determine the worktree path (no argument, event, or context)"
[ -d "$WORKTREE" ] || die "worktree path does not exist: $WORKTREE"
WORKTREE="$(canon_dir "$WORKTREE")" || die "cannot resolve worktree path"

# Look for .herdr-allow in the checkout the worktree was created from, then in
# the repository's main checkout. Never copy a checkout onto itself.
ALLOW_FILE=""
for root in "$SRC_ROOT" "$(main_worktree_root "$WORKTREE")"; do
    [ -n "$root" ] && [ -d "$root" ] || continue
    root="$(canon_dir "$root")" || continue
    [ "$root" = "$WORKTREE" ] && continue
    if [ -f "$root/$ALLOW_FILE_NAME" ]; then
        SRC_ROOT="$root"
        ALLOW_FILE="$root/$ALLOW_FILE_NAME"
        break
    fi
done

if [ -z "$ALLOW_FILE" ]; then
    log "no $ALLOW_FILE_NAME found in the source checkout; nothing to copy"
    exit 0
fi

# --- config -----------------------------------------------------------------

OVERWRITE=0
if [ -n "${HERDR_PLUGIN_CONFIG_DIR:-}" ] && [ -f "${HERDR_PLUGIN_CONFIG_DIR}/config" ]; then
    value="$(grep -E '^[[:space:]]*overwrite[[:space:]]*=' "${HERDR_PLUGIN_CONFIG_DIR}/config" \
        | tail -n 1 | cut -d= -f2- | tr -d '[:space:]')"
    case "$value" in 1 | true | yes | on) OVERWRITE=1 ;; esac
fi
case "${HERDR_ALLOW_OVERWRITE:-}" in 1 | true | yes | on) OVERWRITE=1 ;; esac

# --- copy engine ------------------------------------------------------------

COPIED=0 SKIPPED=0 FAILED=0

copy_file() { # $1 = file/symlink path relative to SRC_ROOT
    local rel="$1" src="$SRC_ROOT/$1" dst="$WORKTREE/$1"
    if [ -e "$dst" ] || [ -L "$dst" ]; then
        if [ "$OVERWRITE" -ne 1 ]; then
            SKIPPED=$((SKIPPED + 1))
            return 0
        fi
        rm -f -- "$dst" 2>/dev/null
    fi
    mkdir -p -- "$(dirname -- "$dst")" 2>/dev/null
    # -R so both GNU and BSD cp copy a symlink itself (-P) instead of its target
    if cp -R -P -p -- "$src" "$dst" 2>/dev/null; then
        COPIED=$((COPIED + 1))
        log "copied  $rel"
    else
        FAILED=$((FAILED + 1))
        warn "failed to copy $rel"
    fi
}

handle_match() { # $1 = existing path relative to SRC_ROOT
    local rel="$1" f
    case "$rel" in .git | .git/*) return 0 ;; esac
    if [ -d "$SRC_ROOT/$rel" ] && [ ! -L "$SRC_ROOT/$rel" ]; then
        while IFS= read -r -d '' f; do
            copy_file "$f"
        done < <(cd -- "$SRC_ROOT" && find "$rel" \( -type f -o -type l \) -print0 2>/dev/null)
    else
        copy_file "$rel"
    fi
}

# Expand one glob pattern relative to SRC_ROOT, NUL-separated, without word
# splitting. Runs in a subshell so shopt changes don't leak.
expand_glob() (
    cd -- "$SRC_ROOT" || exit 0
    shopt -s nullglob dotglob
    shopt -s globstar 2>/dev/null || true # bash 3.2 (stock macOS) lacks globstar
    IFS=
    set -- $1
    # a pattern without glob characters passes through literally, so an
    # existence check is what turns "no such file" into "no match"
    for p in "$@"; do
        if [ -e "$p" ] || [ -L "$p" ]; then printf '%s\0' "$p"; fi
    done
)

process_pattern() { # $1 = validated pattern relative to SRC_ROOT
    local pattern="$1" m matched=0
    while IFS= read -r -d '' m; do
        matched=1
        handle_match "$m"
    done < <(expand_glob "$pattern")
    [ "$matched" -eq 1 ] || log "no match for '$pattern' in $SRC_ROOT"
}

# --- read .herdr-allow -------------------------------------------------------

log "herdr-allow: $ALLOW_FILE -> $WORKTREE"
while IFS= read -r line || [ -n "$line" ]; do
    # trim surrounding whitespace; skip blanks and comment lines
    entry="${line#"${line%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    case "$entry" in "" | \#*) continue ;; esac
    # entries must stay inside the repository
    case "$entry" in
    /* | ~*)
        warn "ignoring absolute path entry: $entry"
        continue
        ;;
    .. | ../* | */.. | */../*)
        warn "ignoring path-escaping entry: $entry"
        continue
        ;;
    esac
    entry="${entry#./}"
    entry="${entry%/}"
    [ -n "$entry" ] || continue
    process_pattern "$entry"
done <"$ALLOW_FILE"

log "herdr-allow: copied $COPIED, skipped $SKIPPED existing, failed $FAILED"
[ "$FAILED" -eq 0 ] || exit 1
exit 0
