# Declarative disk layout for fw12-rack-headless, consumed by disko
# (inputs.disko.nixosModules.disko, wired into this host's imports in
# flake.nix). This file -- not a nixos-generate-config scan -- is the
# source of truth for how this host's SSD is carved up, so a replacement
# SSD can be brought up by `clan machines install` instead of a manual
# install followed by hand-patching filesystem UUIDs.
#
# It describes the disk that is ALREADY in the machine (1G EFI + rest
# ext4, as scanned 2026-12-04), so adopting it is a no-op for the running
# system: disko only writes to a disk when you explicitly invoke its
# destroy/format modes. What it does change at eval time is
# fileSystems."/" and "/boot", which disko now generates -- those two
# blocks were deleted from
# hosts/fw12-rack-headless-hardware-configuration.nix to avoid a
# conflicting definition of the same mountpoints.
#
# The `label` lines are load-bearing. disko derives each mount's device as
# /dev/disk/by-partlabel/<label> (lib/types/gpt.nix), and this disk's
# existing GPT names are "EFI" and "root". Disko's own default would be
# "disk-main-ESP"/"disk-main-root", which exist nowhere on this disk --
# taking the default would leave the next rebuild unable to find /.
{
  disko.devices.disk.main = {
    type = "disk";

    # The kernel name, deliberately not /dev/disk/by-id/nvme-Acer_MA200_*:
    # the by-id path embeds the drive's serial number, so it would need
    # editing on precisely the occasion this file exists for (a dead SSD
    # replaced by a different one). This board has one NVMe slot, so
    # nvme0n1 is unambiguous. Note `device` is read only when disko
    # partitions a disk -- mounting goes through by-partlabel, so this
    # string has no effect on an already-installed system.
    device = "/dev/nvme0n1";

    content = {
      type = "gpt";
      partitions = {
        ESP = {
          label = "EFI";
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            # Carried over verbatim from the scan-generated config.
            mountOptions = [
              "fmask=0077"
              "dmask=0077"
            ];
          };
        };
        root = {
          label = "root";
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };
}
