{ config, pkgs, ... }:

{
  # `programs.niri.enable` (native nixpkgs module, no flake needed) just
  # registers niri as a selectable session with whatever display manager is
  # already running (SDDM, for Plasma here). It shows up as an extra option
  # at the login screen — Plasma stays the default, untouched.
  programs.niri.enable = true;

  security.polkit.enable = true;

  # niri-session sets up its own PATH; don't let NixOS's default
  # systemd Environment= clobber it (breaks spawn actions otherwise).
  systemd.user.services.niri.enableDefaultPath = false;

  # Keep the OOM killer away from the compositor. systemd puts user session
  # units at oom_score_adj=+200, which makes niri one of the *most* attractive
  # targets on the machine rather than one of the least. That is not
  # hypothetical: on 2026-12-21 the kernel OOM killer killed niri itself
  # (pid 4461, oom_score_adj:200), and on 2026-12-22 it killed the DMS scope
  # that hosts the lock screen -- see home/dank-material-shell.nix for why
  # that second one is so much worse than it sounds.
  #
  # The measured situation at each OOM was that *userspace held about 1 GiB
  # in total* on a 15 GiB machine, while the GPU's TTM pool held 14.4 GiB and
  # was flagged unreclaimable. So killing userspace could never have freed
  # anything useful; the OOM killer was simply picking the highest-scoring
  # processes, and the session was top of the list. Protecting the session
  # means the killer takes a browser or a slicer instead, which is the
  # outcome you want.
  #
  # 100 is the floor, not a modest choice. The user manager (user@1000) runs
  # at 100 and is unprivileged, so nothing it starts can go lower: ask for
  # -900 and systemd quietly clamps to 100 (checked with systemd-run --user
  # -p OOMScoreAdjust=-900, systemd 262). That is still the protection that
  # matters -- every other user process (DefaultOOMScoreAdjust=200, browsers
  # and slicers included) outranks it by 100 points, ~10% of RAM in the
  # kernel's badness score. Going below 100 would mean lowering user@.service
  # itself from the system side, which drags every app in the session down
  # with it.
  systemd.user.services.niri.serviceConfig.OOMScoreAdjust = 100;

  systemd.user.services.polkit-gnome-authentication-agent-1 = {
    description = "polkit-gnome-authentication-agent-1";
    wantedBy = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1";
      Restart = "on-failure";
    };
  };

  # DMS (dank-material-shell.nix) owns idle detection, auto-lock/suspend,
  # and the lock screen itself — it's meant to replace swayidle+swaylock,
  # not run alongside them. Configure idle timeout/auto-lock in DMS's own
  # Settings UI (lock_screen / power_sleep tabs, Mod+Shift+Comma).
  #
  # On fw12 the sleep-related DMS settings (idle timeouts, custom
  # suspend/hibernate commands) are pinned in hosts/fw12.nix so they route
  # through smart-sleep; see modules/smart-sleep.nix.

  environment.systemPackages = with pkgs; [
    fuzzel
    wl-clipboard

    # niri (>=25.08) integrates xwayland-satellite out of the box: it just
    # needs the binary on $PATH, then it creates the X11 socket, exports
    # $DISPLAY, and spawns it on-demand when an X11 client connects - no KDL
    # config or systemd unit needed. Without this, GTK/wx apps that fall
    # back to or require X11 (e.g. bambu-studio) fail to init at all under
    # niri, while working fine under Plasma Wayland (which always has
    # KWin's XWayland). See docs/wiki/Xwayland.md in the niri source.
    xwayland-satellite
  ];
}
