# Declarative disk layout for fw12, consumed by disko -- the same treatment
# hosts/fw12-rack-headless-disk.nix gives the rack box. See that file for the
# rationale; the notes here are the ones specific to this host.
#
# fw12 is the admin machine, so the reinstall path this file enables is
# asymmetric: fw12 cannot `clan machines install` itself. Bringing it back
# from a dead SSD needs a second machine holding the admin age key (see
# README/secrets notes) -- this file only guarantees that whichever machine
# does the install reproduces the layout without a hand-patched UUID scan.
#
# !! BEFORE THE NEXT REBUILD OF FW12 !!
# The live p3 (swap) has an EMPTY GPT partition name, while / and /boot
# already carry "root" and "EFI". disko derives every device path as
# /dev/disk/by-partlabel/<label>, so swap needs its label set once on the
# running disk or the generated swapDevices entry points at a path that
# does not exist (a failing systemd .swap unit -- noisy, not fatal):
#
#   sudo sgdisk --change-name=3:swap /dev/nvme0n1
#   sudo partprobe /dev/nvme0n1 && sudo udevadm settle
#   ls -l /dev/disk/by-partlabel/swap   # confirm the symlink appeared
#
# That rewrites only the GPT name field -- no filesystem or swap content is
# touched, and it is safe with the swap active.
#
# Sizes below are the layout a REINSTALL should produce, not a byte-exact
# transcript of today's disk: the current install has 936.0G of root and
# 16.89G of swap (odd numbers an installer picked). Sizes are only read when
# disko actually partitions a disk, so the rounding has no effect on the
# running system -- only the labels matter for a live eval.
{
  disko.devices.disk.main = {
    type = "disk";

    # Kernel name rather than /dev/disk/by-id/nvme-NX-1TB_2230_0041721A00076,
    # which embeds this drive's serial and so would need editing on exactly
    # the occasion this file exists for. Single NVMe slot, so unambiguous.
    # Only read when partitioning; mounts resolve via by-partlabel.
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
            mountOptions = [
              "fmask=0077"
              "dmask=0077"
            ];
          };
        };

        # 17G against 15Gi of RAM -- enough to hibernate, which is why it is
        # this size rather than a token couple of gigs. Note nothing here sets
        # boot.resumeDevice (disko's swap type can, via resumeDevice = true);
        # that matches the current config, which doesn't hibernate. Turn it on
        # here rather than in hosts/fw12.nix if that changes.
        swap = {
          label = "swap";
          size = "17G";
          content = {
            type = "swap";
          };
        };

        # Declared last for readability only -- disko gives any size = "100%"
        # partition priority 9001 (lib/types/gpt.nix), so it is allocated
        # after the two fixed-size ones no matter the order here. It lands as
        # p3 on a fresh install, where today's disk has root at p2; partition
        # numbers are irrelevant when everything resolves by-partlabel.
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
