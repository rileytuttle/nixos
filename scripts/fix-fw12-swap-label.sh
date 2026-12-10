#!/usr/bin/env bash
#
# One-time fix for fw12's swap partition before the disko-based config
# (hosts/fw12-disk.nix) takes over. disko resolves every mount by GPT
# partition label (/dev/disk/by-partlabel/<label>) rather than by UUID, and
# fw12's live disk has "EFI" and "root" labels already but swap was created
# with an empty name. Without this, swapDevices resolves to a by-partlabel
# path that doesn't exist, and the matching systemd .swap unit sits waiting
# for it until the default 90s device timeout before giving up -- harmless,
# but it is what turns a boot into a 90-second boot.
#
# Only rewrites the GPT partition name field on partition 3 -- no filesystem
# or swap content is touched, and it's safe to run with that swap active.
# Safe to re-run: if the label is already set, this is a no-op.
#
# Run this ON fw12, as a user who can sudo:
#   ./scripts/fix-fw12-swap-label.sh
#
set -euo pipefail

DEVICE="/dev/nvme0n1"
PARTITION=3
LABEL="swap"

ok()   { printf '  \033[32m==>\033[0m %s\n' "$*"; }
note() { printf '      %s\n' "$*"; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }

if [ "$(hostname)" != "fw12" ]; then
  warn "hostname is '$(hostname)', not 'fw12' -- this script hardcodes"
  warn "$DEVICE and partition $PARTITION, which only match fw12's layout"
  warn "(see hosts/fw12-disk.nix)."
  read -rp "    Continue anyway? [y/N] " reply
  [[ "$reply" =~ ^[Yy]$ ]] || exit 1
fi

if [ -e "/dev/disk/by-partlabel/$LABEL" ]; then
  ok "already labeled -- /dev/disk/by-partlabel/$LABEL exists, nothing to do"
  exit 0
fi

NIX_RUN=(nix --extra-experimental-features "nix-command flakes" shell
  nixpkgs#gptfdisk nixpkgs#parted -c)

ok "setting partition $PARTITION's GPT name to '$LABEL' on $DEVICE"
sudo "${NIX_RUN[@]}" sgdisk --change-name="$PARTITION:$LABEL" "$DEVICE"

ok "re-reading the partition table"
sudo "${NIX_RUN[@]}" partprobe "$DEVICE"
sudo udevadm settle

if [ -e "/dev/disk/by-partlabel/$LABEL" ]; then
  ok "done -- /dev/disk/by-partlabel/$LABEL now exists"
  note "next nixos-rebuild switch --flake .#fw12 (or reboot) should no"
  note "longer hang waiting on the swap device."
else
  warn "/dev/disk/by-partlabel/$LABEL still missing after partprobe -- check"
  warn "\`sudo sgdisk -p $DEVICE\` by hand."
  exit 1
fi
