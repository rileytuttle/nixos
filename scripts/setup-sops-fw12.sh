#!/usr/bin/env bash
#
# One-time bootstrap: wires up sops-nix's GitHub deploy key for fw12, with
# fw12 doubling as the "admin" machine (the one place that holds the admin
# age private key used to edit/re-encrypt secrets later for every host).
#
# What this does NOT do, on purpose:
#   - It never touches git (add/commit/push). Review the diff yourself.
#   - It never runs nixos-rebuild. You run that last, once you're happy.
#   - It only fills in fw12's own two slots in .sops.yaml (&admin, &fw12).
#     elitedesk's and the rack's slots are a separate run of the
#     equivalent steps on those hosts -- see the printed TODO at the end.
#
# Run this ON fw12 itself, from the repo root:
#   ./scripts/setup-sops-fw12.sh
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

NIX_RUN=(nix --extra-experimental-features "nix-command flakes" shell
  nixpkgs#sops nixpkgs#age nixpkgs#ssh-to-age -c)

if [ "$(hostname)" != "fw12" ]; then
  warn "hostname is '$(hostname)', not 'fw12' -- this script reads"
  warn "/etc/ssh/ssh_host_ed25519_key.pub, which only matches fw12's"
  warn "entry in .sops.yaml if actually run on fw12."
  read -rp "    Continue anyway? [y/N] " reply
  [[ "$reply" =~ ^[Yy]$ ]] || exit 1
fi

echo
echo "=== Step 1: admin age key ==="
ADMIN_KEY="$HOME/.config/sops/age/keys.txt"
if [ -f "$ADMIN_KEY" ]; then
  ok "already exists at $ADMIN_KEY, reusing it"
else
  mkdir -p "$(dirname "$ADMIN_KEY")"
  "${NIX_RUN[@]}" age-keygen -o "$ADMIN_KEY"
  chmod 600 "$ADMIN_KEY"
  ok "generated $ADMIN_KEY"
fi
ADMIN_PUB="$(grep -oP '(?<=public key: ).*' "$ADMIN_KEY")"
note "admin public key: $ADMIN_PUB"

echo
echo "=== Step 2: fw12's own host age key ==="
FW12_PUB="$("${NIX_RUN[@]}" sh -c 'ssh-to-age < /etc/ssh/ssh_host_ed25519_key.pub')"
note "fw12 host public key: $FW12_PUB"

echo
echo "=== Step 3: patch .sops.yaml ==="
if grep -q "REPLACE_WITH_YOUR_OWN_AGE_PUBKEY" .sops.yaml; then
  sed -i "s/age1REPLACE_WITH_YOUR_OWN_AGE_PUBKEY/${ADMIN_PUB}/" .sops.yaml
  ok "filled in &admin"
else
  ok "&admin already filled in, leaving it alone"
fi
if grep -q "REPLACE_WITH_FW12_HOST_AGE_PUBKEY" .sops.yaml; then
  sed -i "s/age1REPLACE_WITH_FW12_HOST_AGE_PUBKEY/${FW12_PUB}/" .sops.yaml
  ok "filled in &fw12"
else
  ok "&fw12 already filled in, leaving it alone"
fi

echo
echo "=== Step 4: generate fw12's GitHub deploy keypair ==="
KEYDIR="$(mktemp -d)"
trap 'rm -rf "$KEYDIR"' EXIT
ssh-keygen -t ed25519 -f "$KEYDIR/github_key" -C "fw12 deploy key" -N "" -q
ok "generated keypair"
echo
cat "$KEYDIR/github_key.pub"
echo

pause "Add the public key above to GitHub now
    (Settings -> SSH and GPG keys -> New SSH key, or as a per-repo
    deploy key if that's all you need). This is the one GitHub-side
    step that can't be scripted."

echo
echo "=== Step 5: encrypt it into secrets/fw12.yaml ==="
mkdir -p secrets
PRIV_KEY_CONTENTS="$(cat "$KEYDIR/github_key")"
{
  echo "github_ssh_key: |"
  while IFS= read -r line; do printf '    %s\n' "$line"; done <<<"$PRIV_KEY_CONTENTS"
} > secrets/fw12.yaml
"${NIX_RUN[@]}" sops --encrypt --in-place secrets/fw12.yaml
ok "secrets/fw12.yaml written and encrypted"

echo
echo "=== Step 6: clean up plaintext key material ==="
shred -u "$KEYDIR/github_key" "$KEYDIR/github_key.pub" 2>/dev/null || rm -f "$KEYDIR/github_key" "$KEYDIR/github_key.pub"
ok "deleted $KEYDIR/github_key{,.pub}"

echo
echo "=== Done with the automated part ==="
note "Still to do yourself:"
note "  1. git diff .sops.yaml secrets/fw12.yaml -- sanity check, then commit."
note "  2. Check ~/.ssh/config for anything hand-written before the next"
note "     rebuild -- home-manager's ssh module will now own that file."
note "  3. sudo nixos-rebuild switch --flake .#fw12"
note "  4. ssh -T git@github.com   # confirms it's using the new key"
note ""
note "TODO later, same idea, run on each machine:"
note "  - elitedesk: get its age key, replace REPLACE_WITH_ELITEDESK_HOST_AGE_PUBKEY"
note "    in .sops.yaml, then from fw12 (admin): sops secrets/elitedesk.yaml"
note "  - fw12-rack-headless: same, replace REPLACE_WITH_FW12_RACK_HEADLESS_HOST_AGE_PUBKEY"
