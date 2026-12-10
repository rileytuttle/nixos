# Opt-in home-manager module (wired in flake.nix, not home/default.nix).
# Companion to dank-material-shell.nix: dcal is the account-sync daemon
# (Google/Microsoft/CalDAV/iCloud) that feeds DMS's calendar and agenda
# widgets. Kept as its own file, same reasoning as dank-material-shell.nix,
# so it can be dropped on its own if it doesn't work out.
#
# Needs `inputs` in scope -- fw12's home-manager.extraSpecialArgs in
# flake.nix already provides it.
{ inputs, ... }:

{
  imports = [ inputs.dankcalendar.homeModules.dank-calendar ];

  programs.dank-calendar = {
    enable = true;

    # Nothing else starts dcal (unlike DMS itself, which niri-config.kdl
    # spawns), so use the module's own user service rather than wiring a
    # manual autostart: `dcal run --session --hidden`, WantedBy
    # graphical-session.target.
    systemd.enable = true;
  };
}
