# GUI applications for personal machines. Kept out of home/core.nix so a
# work or headless host can take the shell environment without dragging in
# spotify and a 3D slicer.
{
  pkgs,
  lib,
  inputs,
  ...
}:

let
  # Bitwarden comes from its own, newer nixpkgs lock rather than the system
  # one, which still carries the 2026.8.0 account-switch loop. The long why is
  # on the nixpkgs-bitwarden input in flake.nix.
  bitwardenPkgs = inputs.nixpkgs-bitwarden.legacyPackages.${pkgs.stdenv.hostPlatform.system};
in

{
  # The `terminal` command and the choice of emulator behind it. Here rather
  # than in core.nix for the same reason as everything else in this file: a
  # headless host has nothing to open a window with.
  imports = [ ./terminal.nix ];

  home.packages = with pkgs; [
    bitwardenPkgs.bitwarden-desktop
    discord
    firefox
    # GNOME Disks (the binary is `gnome-disks`), so formatting a USB stick is
    # a dialog rather than a hand-rolled wipefs/sfdisk/mkfs.vfat sequence.
    #
    # This works on fw12 today only because Plasma 6 switches on
    # services.udisks2.enable for us (nixpkgs plasma6.nix). The app is a pure
    # udisks2 D-Bus front-end -- without that daemon it opens to an empty
    # window and can see no devices at all. There is no home-manager option
    # for udisks2 since it is a system service, which is why nothing here
    # declares the dependency. So: if niri ever fully displaces Plasma on
    # this host, modules/niri.nix has to pick up `services.udisks2.enable`
    # explicitly or this silently stops working.
    gnome-disk-utility
    # Nightly, not the 2021.01 release `openscad` points at. 2021.01 renders
    # with CGAL; the nightly defaults to the Manifold backend, which is the
    # whole reason for being here -- on keysmart-clone.scad, F6 goes from
    # 4.9s to 0.12s and the full run 16.3s to 2.6s (BOSL2's parse/evaluate
    # got ~4x quicker too, which is the rest of that wall time). Note this
    # is single-threaded either way: neither build links TBB, so the win is
    # the algorithm, not cores.
    #
    # No GL wrapper needed on NixOS, and the nightly ships its own
    # .desktop. On a foreign distro the same package needs nixGL for the
    # host's GL driver -- that wrapper belongs in the repo that owns such a
    # host, not here.
    openscad-unstable
    rpi-imager
    signal-desktop
    slack
    spotify
    vlc
    xemu
    xournalpp
  ];

  # Pin the slack:// URI scheme to the Slack desktop app. This is an
  # activation script and NOT xdg.mimeApps.enable: that option symlinks
  # ~/.config/mimeapps.list
  # into the read-only nix store; Slack rewrites that file itself on every
  # launch to re-register as a handler, that rewrite then fails with
  # "Read-only file system", and Slack hangs on "Launching..." forever instead
  # of opening.
  home.activation.slackMimeDefault = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD ${pkgs.xdg-utils}/bin/xdg-mime default slack.desktop x-scheme-handler/slack
  '';
}
