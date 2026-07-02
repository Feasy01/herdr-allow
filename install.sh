#!/bin/sh
# Install the herdr-allow plugin into herdr.
#
#   curl -fsSL https://raw.githubusercontent.com/Feasy01/herdr-allow/main/install.sh | sh
#
# or from a local clone (links the checkout so your edits apply live):
#
#   ./install.sh
#
# A different fork/repo can be passed as the first argument or via
# HERDR_ALLOW_REPO, e.g. `./install.sh you/herdr-allow`.
set -eu

REPO="${HERDR_ALLOW_REPO:-Feasy01/herdr-allow}"
[ $# -ge 1 ] && REPO="$1"

say() { printf '%s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v herdr >/dev/null 2>&1 \
    || fail "herdr is not installed. Get it first: curl -fsSL https://herdr.dev/install.sh | sh"

# When run from a cloned checkout, link that checkout instead of fetching.
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || script_dir=""
if [ -n "$script_dir" ] && [ -f "$script_dir/herdr-plugin.toml" ] &&
    grep -q '^id[[:space:]]*=[[:space:]]*"herdr-allow"' "$script_dir/herdr-plugin.toml"; then
    say "Linking local checkout: $script_dir"
    herdr plugin link "$script_dir"
else
    command -v git >/dev/null 2>&1 || fail "git is required to install from GitHub"
    say "Installing from GitHub: $REPO"
    herdr plugin install "$REPO" --yes
fi

say ""
say "herdr-allow is installed. Put a .herdr-allow file in your repository root,"
say "listing the gitignored files new worktrees should receive:"
say ""
say "  .env"
say "  .env.*"
say "  secrets/"
say ""
say "Every worktree herdr creates from that repo now gets those files copied in."
