# Opt-in home-manager module (wired in flake.nix, not home/default.nix).
# Used by fw12 and (via ~/havoc-nix-dotfiles importing this file by path)
# rt-dellpromax. Separate from home/niri.nix so DMS itself can be turned off
# independently of the niri session, in case it doesn't work out.
#
# Needs `inputs` in scope — on standalone home-manager configs that means
# passing extraSpecialArgs = { inherit inputs; } to homeManagerConfiguration.
{ inputs, ... }:

{
  imports = [ inputs.dms.homeModules.dank-material-shell ];

  programs.dank-material-shell = {
    enable = true;

    # Autostarted by the `spawn-at-startup "dms" "run"` line in
    # home/niri-config.kdl instead of via systemd, so leave this off to
    # avoid spawning it twice.
    systemd.enable = false;

    enableSystemMonitoring = true;
    enableDynamicTheming = true;
    enableAudioWavelength = true;

    settings = {
      theme = "dark";
      dynamicTheming = true;

      # Idle behavior, split by power source (DMS Settings: Mod+Shift+Comma
      # -> Power & Sleep -> Idle Settings). *MonitorTimeout just blanks the
      # screen (DPMS off) without sleeping anything; *SuspendTimeout is the
      # one that actually suspends. Common to every DMS host so it doesn't
      # drift between fw12 and rt-dellpromax -- override individual keys
      # per-host (e.g. fw12.nix's customPowerAction* for smart-sleep) rather
      # than copying this whole block.
      #
      # On AC: go dark after a while, but never suspend on our own -- these
      # machines are generally docked or plugged in and fine left running.
      # acSuspendTimeout = 0 is DMS's own units for "Never", which also
      # makes acSuspendBehavior moot on AC (nothing ever triggers it there).
      acMonitorTimeout = 600;
      acSuspendTimeout = 0;
      acSuspendBehavior = 0;
      acLockTimeout = 900;

      # On battery: blank quickly, then lock and suspend on the normal
      # laptop timeline. batterySuspendBehavior stays plain "Suspend" (0)
      # rather than DMS's own Hibernate/SuspendThenHibernate -- see
      # fw12.nix's customPowerActionSuspend comment for why.
      batteryMonitorTimeout = 120;
      batterySuspendTimeout = 600;
      batterySuspendBehavior = 0;
      batteryLockTimeout = 300;

      lockBeforeSuspend = true;
    };
  };

  # Add our toggle script for Kakoune notes
  home.file.".local/bin/toggle-kakoune-notes.sh".text = builtins.readFile ./toggle-kakoune-notes.sh;
  home.file.".local/bin/toggle-kakoune-notes.sh".executable = true;
}
