# Opt-in home-manager module (wired in flake.nix, not home/default.nix).
# Used by fw12, and by other repos' configs importing this file by path.
# Separate from home/niri.nix so DMS itself can be turned off independently
# of the niri session, in case it doesn't work out.
#
# Needs `inputs` in scope — on standalone home-manager configs that means
# passing extraSpecialArgs = { inherit inputs; } to homeManagerConfiguration.
{ inputs, ... }:

{
  imports = [ inputs.dms.homeModules.dank-material-shell ];

  programs.dank-material-shell = {
    enable = true;

    # Run DMS as a systemd user unit rather than niri's
    # `spawn-at-startup "dms" "run"` (that line is removed from
    # home/niri-config.kdl to avoid spawning it twice).
    #
    # This is not a stylistic preference -- it fixes a way the machine can
    # brick itself, found on 2026-12-23. DMS hosts the lock screen. On
    # 2026-12-22 the session was locked at 15:04, and at 17:55 the kernel OOM
    # killer killed the whole app-niri-dms-*.scope. ext-session-lock then does
    # the correct, secure thing: with the locking client gone, niri refuses to
    # expose the desktop, keeps the session locked, and paints a solid colour
    # on every output. That is the "red/maroon screen that only a hard reset
    # fixes" -- the compositor, the kernel and the GPU were all healthy the
    # whole time, ssh worked, and niri reported both displays correctly
    # modeset. Nothing was wrong except that the one process allowed to
    # unlock the screen had been killed.
    #
    # A spawn-at-startup child cannot be fixed: niri never restarts it, and
    # there is no unit to hang settings off. As a unit it gets both halves of
    # the fix -- the module already sets Restart="on-failure", which covers an
    # OOM kill, and OOMScoreAdjust below stops it being a preferred victim in
    # the first place.
    systemd.enable = true;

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
      # drift between them -- override individual keys per-host (e.g.
      # fw12.nix's customPowerAction* for smart-sleep) rather than copying
      # this whole block.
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

  # Protect the lock screen from the OOM killer. Mirrors the niri.service
  # setting in modules/niri.nix; see the long note on systemd.enable above for
  # what happens when this process dies while the session is locked. Slightly
  # less protected than niri itself (100, the lowest a user unit can get --
  # see modules/niri.nix) so that if it ever comes to a choice between the
  # two, the compositor is the last thing standing; still well under the 200
  # every other user process runs at.
  systemd.user.services.dms.Service.OOMScoreAdjust = 150;

  # Add our toggle script for Kakoune notes
  home.file.".local/bin/toggle-kakoune-notes.sh".text = builtins.readFile ./toggle-kakoune-notes.sh;
  home.file.".local/bin/toggle-kakoune-notes.sh".executable = true;
}
