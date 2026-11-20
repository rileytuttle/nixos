#!/usr/bin/env bash
# Standalone tests for the pure bash/jq logic in claude-container.sh -- the
# parts that don't need a real podman/docker to exercise. Run directly
# (`bash pkgs/claude-container/tests.sh`) or via `nix flake check`
# (`.#claude-container-tests`), which runs this same script in a sandbox.
#
# These mirror claude-container.sh by hand rather than sourcing it: the real
# script also detects a container runtime and `die`s without one, which
# would make every test here depend on podman/docker being installed. Keep
# the snippets below in sync if the logic in claude-container.sh changes.
set -euo pipefail

failures=0
pass() { printf 'ok   - %s\n' "$1"; }
fail() {
    printf 'FAIL - %s: %s\n' "$1" "$2" >&2
    failures=$((failures + 1))
}

# ---- github MCP server seeding (claude-container.sh, "The github MCP
# server, seeded at user scope ...") -------------------------------------

test_github_seed_fresh() {
    local home claude_json
    home="$(mktemp -d)"
    claude_json="$home/.claude.json"

    [ -s "$claude_json" ] || echo '{}' >"$claude_json"
    if ! jq -e '.mcpServers.github' "$claude_json" >/dev/null 2>&1; then
        local tmp
        tmp="$(mktemp)"
        jq '.mcpServers.github = {
                type: "stdio",
                command: "github-mcp-server",
                args: ["stdio"],
                env: {GITHUB_PERSONAL_ACCESS_TOKEN: "${GITHUB_PERSONAL_ACCESS_TOKEN}"}
            }' "$claude_json" >"$tmp"
        mv "$tmp" "$claude_json"
    fi

    # shellcheck disable=SC2016 # deliberately literal: this is the unexpanded placeholder we expect on disk
    if [ "$(jq -r '.mcpServers.github.command' "$claude_json")" = "github-mcp-server" ] &&
        [ "$(jq -r '.mcpServers.github.env.GITHUB_PERSONAL_ACCESS_TOKEN' "$claude_json")" = '${GITHUB_PERSONAL_ACCESS_TOKEN}' ]; then
        pass "github seed: fresh file gets the entry, token left as a literal placeholder"
    else
        fail "github seed: fresh file" "unexpected content: $(cat "$claude_json")"
    fi

    rm -rf "$home"
}

test_github_seed_merge_and_idempotent() {
    local home claude_json before after
    home="$(mktemp -d)"
    claude_json="$home/.claude.json"

    jq -n '{mcpServers: {other: {type: "stdio", command: "foo"}}, numStartups: 5}' >"$claude_json"

    [ -s "$claude_json" ] || echo '{}' >"$claude_json"
    if ! jq -e '.mcpServers.github' "$claude_json" >/dev/null 2>&1; then
        local tmp
        tmp="$(mktemp)"
        jq '.mcpServers.github = {type: "stdio", command: "github-mcp-server", args: ["stdio"], env: {GITHUB_PERSONAL_ACCESS_TOKEN: "${GITHUB_PERSONAL_ACCESS_TOKEN}"}}' "$claude_json" >"$tmp"
        mv "$tmp" "$claude_json"
    fi

    if [ "$(jq -r '.mcpServers.other.command' "$claude_json")" = "foo" ] &&
        [ "$(jq -r '.numStartups' "$claude_json")" = "5" ] &&
        [ "$(jq -r '.mcpServers.github.command' "$claude_json")" = "github-mcp-server" ]; then
        pass "github seed: merges in without disturbing existing mcpServers/settings"
    else
        fail "github seed: merge" "unexpected content: $(cat "$claude_json")"
    fi

    before="$(cat "$claude_json")"
    if ! jq -e '.mcpServers.github' "$claude_json" >/dev/null 2>&1; then
        fail "github seed: idempotency" "second check thinks the entry is missing"
    fi
    after="$(cat "$claude_json")"
    if [ "$before" = "$after" ]; then
        pass "github seed: re-running leaves an already-seeded file untouched"
    else
        fail "github seed: idempotency" "file changed on a second pass"
    fi

    rm -rf "$home"
}

# ---- per-repo secrets file (claude-container.sh, "---- per-repo secrets
# ----") -------------------------------------------------------------------

source_secrets() {
    local xdg_config="$1" workdir="$2"
    local secrets_file="$xdg_config/claude-container/secrets$workdir/env"
    if [ -f "$secrets_file" ]; then
        set -a
        # shellcheck disable=SC1090
        source "$secrets_file"
        set +a
    fi
}

test_secrets_file_absent() {
    local xdg_config workdir
    xdg_config="$(mktemp -d)"
    workdir="$(mktemp -d)"

    ( unset GITHUB_PERSONAL_ACCESS_TOKEN
      source_secrets "$xdg_config" "$workdir"
      if [ -z "${GITHUB_PERSONAL_ACCESS_TOKEN:-}" ]; then
          pass "secrets file: no file -> token stays unset"
      else
          fail "secrets file: absent" "token became '${GITHUB_PERSONAL_ACCESS_TOKEN:-}' with no file present"
      fi
    )

    rm -rf "$xdg_config" "$workdir"
}

test_secrets_file_present_and_isolated() {
    local xdg_config workdir other_workdir secrets_file
    xdg_config="$(mktemp -d)"
    workdir="$(mktemp -d)"
    other_workdir="$(mktemp -d)"
    secrets_file="$xdg_config/claude-container/secrets$workdir/env"
    mkdir -p "$(dirname "$secrets_file")"
    echo 'GITHUB_PERSONAL_ACCESS_TOKEN=ghp_from_secrets_file' >"$secrets_file"

    ( source_secrets "$xdg_config" "$workdir"
      if [ "${GITHUB_PERSONAL_ACCESS_TOKEN:-}" = "ghp_from_secrets_file" ]; then
          pass "secrets file: present -> sourced into the environment"
      else
          fail "secrets file: present" "token was '${GITHUB_PERSONAL_ACCESS_TOKEN:-}', expected ghp_from_secrets_file"
      fi
    )

    ( unset GITHUB_PERSONAL_ACCESS_TOKEN
      source_secrets "$xdg_config" "$other_workdir"
      if [ -z "${GITHUB_PERSONAL_ACCESS_TOKEN:-}" ]; then
          pass "secrets file: a different repo's secrets never leak across"
      else
          fail "secrets file: isolation" "other_workdir picked up a token it has no file for"
      fi
    )

    rm -rf "$xdg_config" "$workdir" "$other_workdir"
}

# ---- resume-by-default / --fresh (claude-container.sh, the cmd=(claude)
# branch) ------------------------------------------------------------------

build_cmd() {
    local fresh="$1" shell="$2"
    shift 2
    local claude_args=("$@")
    local cmd=()
    if [ "$shell" = 1 ]; then
        cmd=(bash)
    else
        cmd=(claude)
        local has_resume_flag=0
        local a
        for a in "${claude_args[@]}"; do
            case "$a" in
            -c | --continue | -r | --resume | --resume=*) has_resume_flag=1; break ;;
            esac
        done
        if [ "$fresh" = 0 ] && [ "$has_resume_flag" = 0 ]; then
            cmd+=(--continue)
        fi
        cmd+=("${claude_args[@]}")
    fi
    printf '%s\n' "${cmd[@]}"
}

assert_cmd() {
    local desc="$1" expected="$2"
    shift 2
    local actual
    actual="$(build_cmd "$@" | tr '\n' ' ')"
    actual="${actual% }"
    if [ "$actual" = "$expected" ]; then
        pass "$desc"
    else
        fail "$desc" "got '$actual', expected '$expected'"
    fi
}

test_resume_flag_logic() {
    assert_cmd "resume: default injects --continue" "claude --continue" 0 0
    assert_cmd "resume: --fresh skips it" "claude" 1 0
    assert_cmd "resume: backs off for an explicit -c" "claude -c" 0 0 -c
    assert_cmd "resume: backs off for an explicit --resume" "claude --resume abc123" 0 0 --resume abc123
    assert_cmd "resume: still injects alongside other claude args" "claude --continue -p please help me" 0 0 -p please help me
    assert_cmd "resume: --shell is unaffected" "bash" 0 1
}

# ---- --wipe (claude-container.sh, "--wipe: everything --continue/--resume
# would find ...") ----------------------------------------------------------

do_wipe() {
    local home="$1" workdir="$2"
    local claude_json="$home/.claude.json"
    local session_dir
    session_dir="$home/.claude/projects/$(printf '%s' "$workdir" | tr / -)"
    if [ -d "$session_dir" ]; then
        rm -rf "$session_dir"
    fi
    if [ -f "$claude_json" ] && jq -e --arg p "$workdir" '.projects[$p]' "$claude_json" >/dev/null 2>&1; then
        local tmp
        tmp="$(mktemp)"
        jq --arg p "$workdir" 'del(.projects[$p])' "$claude_json" >"$tmp"
        mv "$tmp" "$claude_json"
    fi
}

test_wipe() {
    local home workdir other_workdir claude_json
    home="$(mktemp -d)"
    workdir="/home/test/some-repo"
    other_workdir="/home/test/other-repo"
    claude_json="$home/.claude.json"

    mkdir -p "$home/.claude/projects/$(printf '%s' "$workdir" | tr / -)"
    echo '{"id":"session1"}' >"$home/.claude/projects/$(printf '%s' "$workdir" | tr / -)/session1.jsonl"
    mkdir -p "$home/.claude/projects/$(printf '%s' "$other_workdir" | tr / -)"
    echo '{"id":"othersession"}' >"$home/.claude/projects/$(printf '%s' "$other_workdir" | tr / -)/other.jsonl"
    jq -n --arg p "$workdir" --arg o "$other_workdir" \
        '{projects: {($p): {hasTrustDialogAccepted: true}, ($o): {hasTrustDialogAccepted: true}}, numStartups: 3}' \
        >"$claude_json"

    do_wipe "$home" "$workdir"

    if [ ! -d "$home/.claude/projects/$(printf '%s' "$workdir" | tr / -)" ] &&
        ! jq -e --arg p "$workdir" '.projects[$p]' "$claude_json" >/dev/null 2>&1; then
        pass "wipe: removes the target repo's session dir and projects entry"
    else
        fail "wipe: target removal" "session dir or projects entry for $workdir survived"
    fi

    if [ -d "$home/.claude/projects/$(printf '%s' "$other_workdir" | tr / -)" ] &&
        jq -e --arg o "$other_workdir" '.projects[$o]' "$claude_json" >/dev/null 2>&1; then
        pass "wipe: leaves a different repo's state alone"
    else
        fail "wipe: isolation" "other_workdir's state was touched too"
    fi

    # Idempotency: wiping again with nothing left to wipe must not error.
    if do_wipe "$home" "$workdir"; then
        pass "wipe: running again with nothing to wipe is a no-op, not an error"
    else
        fail "wipe: idempotency" "do_wipe exited nonzero on an already-wiped repo"
    fi

    rm -rf "$home"
}

test_github_seed_fresh
test_github_seed_merge_and_idempotent
test_secrets_file_absent
test_secrets_file_present_and_isolated
test_resume_flag_logic
test_wipe

if [ "$failures" -eq 0 ]; then
    echo "all claude-container tests passed"
else
    echo "$failures claude-container test(s) failed" >&2
    exit 1
fi
