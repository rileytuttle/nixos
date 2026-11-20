# MCP servers in claude-container -- status and next steps

What's done, what's left, and how to pick this back up.

## What's done

- `default.nix` adds `github-mcp-server` (GitHub's official MCP server, from
  nixpkgs, pinned to the same rev as the rest of the image) to the
  container's `contents`, plus `jq` to the wrapper's own runtime inputs.
- `claude-container.sh` seeds a `github` entry into `$home/.claude.json` at
  **user scope** on every launch (idempotent -- written once, merged in
  without touching anything already there). That makes it available in
  whatever repo you mount, not just ones with their own `.mcp.json`.
- The entry's `env.GITHUB_PERSONAL_ACCESS_TOKEN` is the literal string
  `${GITHUB_PERSONAL_ACCESS_TOKEN}` -- Claude Code expands that from its own
  process environment when it spawns the server, so the token is never
  written to disk by this script.
- `GITHUB_PERSONAL_ACCESS_TOKEN` was added to the `--env` passthrough
  allowlist, so it reaches the container when it's set on the host.
- Per-repo secrets: before building the container's env, the wrapper checks
  for a file at `$XDG_CONFIG_HOME/claude-container/secrets$WORKDIR/env`
  (`$WORKDIR` = the absolute path of the mounted repo) and `source`s it like
  a `.env` file if present. This lives outside any repo tree on purpose --
  a cloned repo can never ship or gitignore one for you, only you can put a
  file at that path. Sourcing only matters for vars that are *also* on the
  `--env` passthrough allowlist in the script; anything else in the file is
  inert.
- Net effect: no token anywhere (no export, no secrets file) -> the
  `github` MCP server is still listed, but `GITHUB_PERSONAL_ACCESS_TOKEN`
  expands to empty and any real GitHub API call it makes will fail auth.
  That's today's "off" state -- see Open questions below if that's not what
  you want.

All of this has been built (`nix build .#claude-container`) and the jq
seeding/sourcing logic has been unit-tested standalone (mocked `$home`,
mocked `$workdir`, no real container). It has **not** been run through an
actual podman/docker container yet -- do that first.

## How to test (do this first)

1. Pick a repo, decide if you want GitHub access in it:
   - Global, every repo: `export GITHUB_PERSONAL_ACCESS_TOKEN=ghp_...` in
     your shell before running `claude-container`.
   - Just this repo: write
     `$XDG_CONFIG_HOME/claude-container/secrets/<absolute-path-of-the-repo>/env`
     containing `GITHUB_PERSONAL_ACCESS_TOKEN=ghp_...`
     (`mkdir -p` the parent dirs first; `$XDG_CONFIG_HOME` defaults to
     `~/.config`).
   - Neither: leave it unset -- confirms the "off" default is actually off.
2. `claude-container` from that repo. Watch stderr for:
   - `seeded github MCP server into ...` (first run from that `--home` only)
   - `sourced secrets from ...` (only if you made a secrets file)
   - `GITHUB_PERSONAL_ACCESS_TOKEN is not set -- ...` (only if truly unset)
3. Inside the container:
   - `claude mcp list` -- expect `github: github-mcp-server stdio - ✔ Connected`
   - `claude mcp get github` -- sanity-check the resolved config
   - Ask Claude to actually use it, e.g. "list my open PRs in this repo" --
     this is what actually proves the token works, not just that the
     process started.
4. `which github-mcp-server` inside the container, in case the image is
   stale -- `claude-container --reload` forces a fresh image load.

## Open questions / likely next steps

- **Should "no token" hide the tool instead of exposing a broken one?**
  Right now the server is always declared; without a token it just fails
  auth on use. If that's noisy (Claude trying it, getting a 401, every
  session without a token), the alternative is to only seed the
  `mcpServers.github` entry when a token is actually resolvable at launch
  time -- but that makes the *shared*, persisted `$home/.claude.json`
  flip depending on which repo you happen to be launching from, which is
  its own mess (seeding is currently a one-time, idempotent action keyed
  on "does the entry exist", not "is it currently usable"). Worth deciding
  deliberately rather than leaving as an accident.
- **Token scope**: a fine-grained PAT scoped to just the repos you actually
  want Claude touching is safer than a classic PAT with blanket `repo`
  scope. Not yet decided/documented which scopes `github-mcp-server`
  actually needs for your use (read-only browsing vs. opening PRs/issues).
- **Other MCP servers**: the per-repo secrets file mechanism
  (`claude-container/secrets$WORKDIR/env`) generalizes to any other secret
  you'd want scoped to one repo, not just GitHub -- e.g. a Linear/Slack
  token for a work repo you don't want available elsewhere. Adding another
  server means: add its var to the `--env` passthrough allowlist in
  `claude-container.sh`, and either seed it into `$home/.claude.json`
  user-scope (if it should always be present, like github) or commit a
  project-scoped `.mcp.json` in the specific repo (if it's repo-specific
  tooling, like this repo's own `nixos-mcp` in `../../.mcp.json`).
- **Not committed yet.** `git status` shows these changes uncommitted on
  `main` -- commit once you've actually exercised it through a real
  container run.

## Quick reference

| Thing | Where |
|---|---|
| github MCP server definition | seeded into `$home/.claude.json` (`.mcpServers.github`), where `$home` is `--home` / `$XDG_DATA_HOME/claude-container/home` |
| Per-repo secrets file | `$XDG_CONFIG_HOME/claude-container/secrets$WORKDIR/env`, `$WORKDIR` = absolute path of the mounted repo |
| Env passthrough allowlist | `claude-container.sh`, the `for name in ...` loop building `env_args` |
| This repo's own project-scoped server (`nixos-mcp`) | `../../.mcp.json`, approved via `../../.claude/settings.local.json` |
