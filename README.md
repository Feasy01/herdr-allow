# herdr-allow

**Your `.env` files, in every worktree.**

[herdr](https://github.com/ogulcancelik/herdr) spins up a git worktree per
agent, but worktrees only contain tracked files. Your `.env`, API keys, and
local configs stay behind, so agents start in a checkout that doesn't run.

herdr-allow fixes that with one file. List what's allowed to travel in a
`.herdr-allow` file at your repo root:

```gitignore
.env
.env.*
secrets/
```

Every worktree herdr creates (or opens) automatically gets a copy of those
files, even though git ignores them.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/Feasy01/herdr-allow/main/install.sh | sh
```

Or with herdr directly:

```bash
herdr plugin install Feasy01/herdr-allow
```

Or from a clone (links the checkout, so local edits apply live):

```bash
git clone https://github.com/Feasy01/herdr-allow && ./herdr-allow/install.sh
```

Requires `bash`, `git`, and either `jq` or `python3` on `PATH` (Linux, macOS).

## Usage

Create `.herdr-allow` in the root of the repository you create worktrees from.
One entry per line; entries are paths or glob patterns relative to the
repository root. Blank lines and `#` comments are ignored.

```gitignore
# .herdr-allow: files to copy into new worktrees even though git ignores them
.env
.env.*
config/local.settings.json

# whole directories are copied recursively
secrets/

# globs work too (** needs bash >= 4, stock macOS bash 3.2 treats it as *)
docker/**/*.local.yml
```

`.herdr-allow` itself can be committed (recommended, so the whole team shares
it) or gitignored; the plugin reads it from the source checkout's filesystem
either way.

That's it. When herdr creates a worktree, the plugin fires after the checkout
exists and copies every matching file over, preserving relative paths,
permissions, and symlinks (symlinks are copied as links, not followed).

### Where files are copied from

1. The checkout the worktree was created from (normally your main checkout).
2. If no `.herdr-allow` is found there, the repository's main worktree
   (first entry of `git worktree list`) is tried as a fallback.

The plugin never copies a checkout onto itself, and entries that try to escape
the repository (absolute paths, `~`, `..`) are rejected with a warning.

### Overwrite behavior

By default existing files in the worktree are never overwritten: tracked
files that git already checked out are left alone, and re-running the copy is
idempotent. The plugin also runs on `worktree.opened`, so re-opening an older
worktree backfills any allow-listed files it's missing.

To make the copy overwrite instead, create `config` in the plugin's config
directory:

```bash
echo "overwrite = true" >> "$(herdr plugin config-dir herdr-allow)/config"
```

### Manual re-sync

Inside a worktree workspace you can re-run the copy at any time:

```bash
herdr plugin action invoke herdr-allow.copy
```

### Logs

Every run logs what it copied, skipped, and rejected:

```bash
herdr plugin log list --plugin herdr-allow
```

## Security note

Only files listed in `.herdr-allow` are copied. The file is an explicit
allowlist, so secrets don't silently spread to every worktree; you choose what
travels. Worktrees created outside herdr (plain `git worktree add`) are not
seen by the plugin unless you open them in herdr or invoke the action.

## Development

```bash
herdr plugin link .   # register your working copy
tests/run.sh          # run the test suite
```

The test suite sets up throwaway git repos and exercises event-mode,
context-mode, fallback source discovery, skip/overwrite semantics, and
path-escape rejection.
