#!/usr/bin/env bash
#
# Finishes the clan migration of the GitHub deploy key, host by host.
# Run this ON FW12 (the admin machine -- it holds ~/.config/sops/age/keys.txt,
# the only private key that can actually generate/decrypt anything here).
# Safe to re-run: each host is independent and skippable, so running this
# again later to pick up elitedesk or fw12-rack-headless whenever they're
# next reachable does not redo or disturb whatever's already finished.
#
# What's already done (ran inside the Claude Code sandbox, which only had
# access to public key material, never your real admin key):
#   - clan secrets users add riley --age-key <admin pubkey>
#   - clan secrets machines add fw12 <fw12's own pubkey>
#   - hosts/*.nix all declare clan.core.vars.generators.github-ssh-key
#   - home/default.nix points git's github.com SSH use at that generator's
#     runtime path
#
# What this script does, which genuinely needs your real admin key and/or
# physical reach to a given host:
#   - fw12: generates its real key via `clan vars generate` and walks you
#     through swapping it into GitHub (replacing the key fw12 used earlier
#     this session, before the clan migration).
#   - elitedesk / fw12-rack-headless (each skippable if not reachable right
#     now): registers the host's existing SSH-host-key-derived age key with
#     clan, generates its first-time GitHub deploy key, and walks you
#     through adding it to GitHub.
#
# It does NOT run `nixos-rebuild switch` or touch git add/commit beyond what
# `clan` itself does automatically (it commits each secrets/vars change as
# it goes, same as the two commits already in this repo) -- you run the
# actual rebuild + verification yourself, printed at the end for whichever
# hosts got finished this run.
#
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

ok()   { printf '  \033[32m==>\033[0m %s\n' "$*"; }
note() { printf '      %s\n' "$*"; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }
pause() {
  printf '\n\033[36m--> %s\033[0m\n' "$*"
  read -rp "    Press Enter once done... " _
}

NIX_RUN=(nix --extra-experimental-features "nix-command flakes" develop .#clan -c)
DONE_HOSTS=()

if [ "$(hostname)" != "fw12" ]; then
  warn "hostname is '$(hostname)', not 'fw12' -- this needs to run on fw12,"
  warn "the only machine holding the admin key that can generate+encrypt vars."
  read -rp "    Continue anyway? [y/N] " reply
  [[ "$reply" =~ ^[Yy]$ ]] || exit 1
fi

vars_exist() {
  [ -f "vars/per-machine/$1/github-ssh-key/github_ed25519.pub/value" ]
}

# clan vars generate needs an unprivileged user namespace to sandbox the
# generator script. Falls back to --no-sandbox (the generator here is just
# `ssh-keygen`, nothing untrusted) if that's unavailable.
generate_vars() {
  local machine="$1"
  if ! "${NIX_RUN[@]}" clan vars generate "$machine" --generator github-ssh-key 2>&1 | tee /tmp/clan-vars-gen.out; then
    if grep -q "Sandboxing is not available" /tmp/clan-vars-gen.out; then
      warn "sandboxing unavailable, retrying with --no-sandbox"
      "${NIX_RUN[@]}" clan vars generate "$machine" --generator github-ssh-key --no-sandbox
    else
      cat /tmp/clan-vars-gen.out
      return 1
    fi
  fi
  rm -f /tmp/clan-vars-gen.out
}

show_pubkey_and_pause() {
  local machine="$1" context="$2"
  local pubfile="vars/per-machine/${machine}/github-ssh-key/github_ed25519.pub/value"
  echo
  cat "$pubfile"
  echo
  pause "Add the public key above to GitHub for ${machine}
    (Settings -> SSH and GPG keys -> New SSH key, or a per-repo deploy
    key). ${context}"
}

echo
echo "=== fw12 ==="
if vars_exist fw12; then
  ok "already generated, skipping straight to the GitHub step"
else
  generate_vars fw12
fi
show_pubkey_and_pause fw12 "This REPLACES the key you registered for fw12 earlier this session -- delete that old one from GitHub once this new one is added."
DONE_HOSTS+=(fw12)

for machine in elitedesk fw12-rack-headless; do
  echo
  echo "=== $machine ==="
  if vars_exist "$machine"; then
    ok "already generated, skipping straight to the GitHub step"
    show_pubkey_and_pause "$machine" "This is $machine's first GitHub deploy key -- nothing to delete, just add it."
    DONE_HOSTS+=("$machine")
    continue
  fi

  read -rp "Is $machine reachable right now? [y/N] " reachable
  if [[ ! "$reachable" =~ ^[Yy]$ ]]; then
    note "skipping $machine -- rerun this script later once it's up, nothing lost"
    continue
  fi

  echo "On $machine itself (or anywhere that can reach it over SSH), run:"
  echo "    cat /etc/ssh/ssh_host_ed25519_key.pub | nix shell nixpkgs#ssh-to-age -c ssh-to-age"
  read -rp "Paste ${machine}'s age1... public key here: " AGE_KEY
  "${NIX_RUN[@]}" clan secrets machines add "$machine" "$AGE_KEY"
  generate_vars "$machine"
  show_pubkey_and_pause "$machine" "This is $machine's first GitHub deploy key -- nothing to delete, just add it."
  DONE_HOSTS+=("$machine")
done

echo
echo "=== Done with the automated part for: ${DONE_HOSTS[*]} ==="
note "Still to do yourself, per host finished above:"
note "  1. git log -- clan already committed each secrets/vars change as"
note "     it went, same pattern as the two commits already in this repo"
note "     (secrets: add user riley / secrets: add machine fw12)."
note "  2. On that machine: sudo nixos-rebuild switch --flake .#<hostname>"
note "  3. ssh -vT git@github.com -- confirm it offers the path under"
note "     /run/secrets/per-machine/<hostname>/github-ssh-key/ and GitHub"
note "     authenticates."
note ""
note "Once ALL THREE hosts are confirmed working (not just the ones done"
note "this run), the old sops-nix path is dead weight: remove"
note "inputs.sops-nix.nixosModules.sops from each hosts/*.nix, .sops.yaml,"
note "secrets/fw12.yaml, scripts/setup-sops-fw12.sh, and the sops-nix.follows"
note "line in flake.nix's inputs."
