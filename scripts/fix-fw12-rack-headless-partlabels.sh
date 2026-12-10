#!/usr/bin/env bash
#
# Safety net for hosts/fw12-rack-headless-disk.nix. That file assumes the
# ESP and root partitions on this host's live disk are already named "EFI"
# and "root" (true as of the 2026-12-04 scan it was written from), which is
# what lets disko adopt the disk as a no-op instead of reformatting it.
# disko resolves every mount as /dev/disk/by-partlabel/<label>, so if that
# assumption has drifted -- a reinstall, a repartition, whatever -- the next
# switch loses "/" or "/boot" instead of just taking 90s to boot like fw12's
# swap did. This checks the assumption and fixes it if it's wrong, rather
# than relabeling blindly, since this host has no fixed partition numbering
# to hardcode against (unlike fw12's known p2/p3 swap case).
#
# Identifies the ESP/root partitions by their CURRENT mountpoint (/boot,
# /), not by partition number, so it works regardless of how they're
# numbered on disk. Only rewrites a GPT name field when it doesn't already
# match -- no filesystem content is touched either way. Safe to re-run.
#
# Run this ON fw12-rack-headless, as a user who can sudo:
#   ./scripts/fix-fw12-rack-headless-partlabels.sh
#
set -euo pipefail

ok()   { printf '  \033[32m==>\033[0m %s\n' "$*"; }
note() { printf '      %s\n' "$*"; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }

if [ "$(hostname)" != "fw12-rack-headless" ]; then
  warn "hostname is '$(hostname)', not 'fw12-rack-headless' -- this script"
  warn "checks the /boot and / partitions against the labels"
  warn "hosts/fw12-rack-headless-disk.nix expects for that host specifically."
  read -rp "    Continue anyway? [y/N] " reply
  [[ "$reply" =~ ^[Yy]$ ]] || exit 1
fi

NIX_RUN=(nix --extra-experimental-features "nix-command flakes" shell
  nixpkgs#gptfdisk nixpkgs#parted -c)

fix_one() {
  local mountpoint="$1" label="$2"

  if [ -e "/dev/disk/by-partlabel/$label" ]; then
    ok "$mountpoint: already labeled '$label', nothing to do"
    return
  fi

  local dev part_num disk
  dev="$(findmnt -n -o SOURCE --target "$mountpoint")"
  part_num="$(lsblk -n -o PARTN "$dev")"
  disk="/dev/$(lsblk -n -o PKNAME "$dev")"

  if [ -z "$part_num" ] || [ -z "$disk" ] || [ "$disk" = "/dev/" ]; then
    warn "$mountpoint: couldn't resolve $dev to a disk + partition number"
    warn "via lsblk -- fix by hand with sgdisk -p <disk>."
    return 1
  fi

  ok "$mountpoint: $dev is partition $part_num on $disk, missing label '$label' -- setting it"
  sudo "${NIX_RUN[@]}" sgdisk --change-name="$part_num:$label" "$disk"
  sudo "${NIX_RUN[@]}" partprobe "$disk"
  sudo udevadm settle

  if [ -e "/dev/disk/by-partlabel/$label" ]; then
    ok "$mountpoint: now labeled '$label'"
  else
    warn "$mountpoint: still missing /dev/disk/by-partlabel/$label after partprobe"
    return 1
  fi
}

status=0
fix_one "/boot" "EFI" || status=1
fix_one "/" "root" || status=1

if [ "$status" -eq 0 ]; then
  note "both labels check out -- the disko switch should mount the"
  note "existing partitions as-is."
else
  note "see warnings above -- resolve by hand before switching to the"
  note "disko-based config on this host."
fi
exit "$status"
