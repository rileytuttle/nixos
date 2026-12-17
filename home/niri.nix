# Opt-in home-manager module (wired in flake.nix, not home/default.nix).
# Used by fw12 (as a NixOS home-manager user) and by standalone
# home-manager configs in other repos that import this file by path — keep
# it host-agnostic; it must not assume NixOS. Host-specific settings go in
# the unmanaged local.kdl instead (see the bottom of niri-config.kdl).
#
# Delivers niri-config.kdl (this repo's copy, based on niri's stock default
# config plus the DMS spawn/keybinds below). Kept as its own file, separate
# from home/default.nix, so it's a single import to delete if niri doesn't
# work out.
#
# config.kdl `include`s an unmanaged ~/.config/niri/local.kdl (not declared
# here on purpose) for scratch tweaks that shouldn't need a rebuild.
{ pkgs, ... }:

{
  # The Mod+T bind and the kakoune notepad toggle both spawn `terminal`, so
  # this module brings it along instead of assuming the host also took
  # home/default.nix -- a config can take niri without it.
  imports = [ ./terminal.nix ];

  # playerctl backs config.kdl's XF86AudioPlay/Next/Prev/Stop binds below.
  # jq backs niri-quadrant.sh (parses `niri msg -j` output for the Mod+4
  # bind) -- declared here rather than assumed from elsewhere, since this
  # module has to stand on its own per the file header above.
  home.packages = with pkgs; [ wvkbd playerctl jq ];
  xdg.configFile."niri/config.kdl".source = ./niri-config.kdl;

  # Backs the Mod+4 bind: sends the focused window to a floating "pip" grid
  # workspace (created on demand) and arranges it there in a 2x2 grid.
  home.file.".local/bin/niri-quadrant.sh" = {
    text = builtins.readFile ./niri-quadrant.sh;
    executable = true;
  };
}
