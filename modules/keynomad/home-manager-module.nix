# keynomad for standalone home-manager (a non-NixOS host, e.g. plain Ubuntu +
# niri). Same two portal bridges as nixos-module.nix, but standalone
# home-manager has no xdg.portal module and no systemd.packages equivalent --
# it only installs units it is told about -- so this declares everything the
# NixOS module gets for free from that module.
{
  lib,
  pkgs,
  ...
}:

let
  niri-input-portal = pkgs.callPackage ./pkgs/niri-input-portal { };
  niri-kdeconnect-portal = pkgs.callPackage ./pkgs/niri-kdeconnect-portal { };

  # The one root-level step. xdg-desktop-portal finds *.portal files by
  # reading ONE hardcoded directory (DATADIR "/xdg-desktop-portal/portals" --
  # src/xdp-portal-impl.c) and does NOT walk XDG_DATA_DIRS for it, so a
  # backend sitting in ~/.nix-profile/share is invisible no matter what
  # XDG_DATA_DIRS says: xdg-desktop-portal only publishes a frontend it found
  # an impl for, so the symptom is a missing interface, not a degraded one.
  # Hence a copy into /usr/share. Cheap to keep correct: both .portal files
  # are a few static lines naming a D-Bus name and some interfaces, with no
  # store path in them, so this never goes stale when the packages rebuild
  # and only has to run once per machine.
  #
  # The D-Bus service files are NOT subject to this -- the session bus does
  # read XDG_DATA_DIRS -- so those stay in home.packages below, and carry the
  # actual store paths to the binaries.
  portalSetup = pkgs.writeShellApplication {
    name = "keynomad-portal-host-setup";
    text = ''
      export PATH=/usr/sbin:/usr/bin:/sbin:/bin
      DEST_DIR=/usr/share/xdg-desktop-portal/portals

      check_only=0
      if [ "''${1:-}" = "--check" ]; then
        check_only=1
      fi

      say() { printf '%s\n' "$*"; }

      check_one() {
        src="$1"; dest="$2"
        if [ -e "$dest" ] && cmp -s "$src" "$dest"; then
          say "  ok      $dest is installed and current"
        elif [ -e "$dest" ]; then
          say "  STALE   $dest differs from $src"
        else
          say "  MISSING $dest"
        fi
      }

      if [ "$check_only" = 1 ]; then
        say "keynomad portal backends:"
        check_one "${niri-input-portal}/share/xdg-desktop-portal/portals/niri-input.portal" \
          "$DEST_DIR/niri-input.portal"
        check_one "${niri-kdeconnect-portal}/share/xdg-desktop-portal/portals/niri-kdeconnect.portal" \
          "$DEST_DIR/niri-kdeconnect.portal"
        exit 0
      fi

      if [ "$(id -u)" -ne 0 ]; then
        say "keynomad-portal-host-setup needs root to write under $DEST_DIR."
        exec sudo "$0" "$@"
      fi

      say "==> installing $DEST_DIR/niri-input.portal"
      install -Dm644 "${niri-input-portal}/share/xdg-desktop-portal/portals/niri-input.portal" \
        "$DEST_DIR/niri-input.portal"
      say "==> installing $DEST_DIR/niri-kdeconnect.portal"
      install -Dm644 "${niri-kdeconnect-portal}/share/xdg-desktop-portal/portals/niri-kdeconnect.portal" \
        "$DEST_DIR/niri-kdeconnect.portal"

      cat <<'EOF'

Done. Now, as your normal user (not root):

    systemctl --user restart xdg-desktop-portal.service
    busctl --user get-property org.freedesktop.portal.Desktop \
        /org/freedesktop/portal/desktop \
        org.freedesktop.portal.InputCapture SupportedCapabilities

That should print "u 3" (keyboard | pointer). If it still says "No such
interface", xdg-desktop-portal did not pick the backend up -- check
    journalctl --user -u xdg-desktop-portal -n 50
EOF
    '';
  };
in
{
  home.packages = [
    pkgs.deskflow
    niri-input-portal
    niri-kdeconnect-portal
    portalSetup # `keynomad-portal-host-setup` / `--check`
  ];

  # Both are Type=dbus + BusName, with SystemdService= in each package's D-Bus
  # service file, so xdg-desktop-portal can activate them on demand -- but
  # on-demand is too late. It reads each backend's capability property once, at
  # its own startup, over a proxy created with DO_NOT_AUTO_START: a backend
  # that is only activatable answers 0, that answer is cached for the session,
  # and nothing ever corrects it. You get an interface that exists and refuses
  # everything (SupportedCapabilities u 0 / AvailableDeviceTypes u 2, against
  # u 3 / u 3 asking the backends directly), which deskflow reports as the
  # same "CreateSession failed" as no backend at all.
  #
  # Hence WantedBy=niri.service: they come up with the compositor, ordered
  # before xdg-desktop-portal. Deliberately NOT graphical-session.target --
  # that is what would start a niri portal backend in a GNOME session on the
  # same machine. Routing stays per-desktop (niri-portals.conf below).
  systemd.user.services.niri-input-portal = {
    Unit = {
      Description = "InputCapture portal backend for niri";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      ConditionEnvironment = "WAYLAND_DISPLAY";
      Before = [ "xdg-desktop-portal.service" ];
    };
    Service = {
      Type = "dbus";
      BusName = "org.freedesktop.impl.portal.desktop.niri-input";
      ExecStart = lib.getExe niri-input-portal;
      Restart = "on-failure";
      RestartSec = 1;
      Slice = "session.slice";
    };
    Install.WantedBy = [ "niri.service" ];
  };

  systemd.user.services.niri-kdeconnect-portal = {
    Unit = {
      Description = "RemoteDesktop portal backend for niri";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      ConditionEnvironment = "WAYLAND_DISPLAY";
      Before = [ "xdg-desktop-portal.service" ];
    };
    Service = {
      Type = "dbus";
      BusName = "org.freedesktop.impl.portal.desktop.niri_kdeconnect";
      ExecStart = lib.getExe niri-kdeconnect-portal;
      Restart = "on-failure";
      RestartSec = 1;
      Slice = "session.slice";
    };
    Install.WantedBy = [ "niri.service" ];
  };

  # xdg-desktop-portal looks for "<XDG_CURRENT_DESKTOP>-portals.conf"
  # lowercased; niri's session sets XDG_CURRENT_DESKTOP=niri, so this is read
  # under niri and nowhere else. Clipboard has to be routed to niri-input too
  # and it is not optional: the clipboard portal attaches to a session some
  # other portal created, so if it lands on a different backend that backend
  # is asked about a session it has never heard of, RequestClipboard fails,
  # and the caller throws the session away and opens a new one -- a
  # create/destroy loop that never gets as far as capturing.
  xdg.configFile."xdg-desktop-portal/niri-portals.conf".text = ''
    [preferred]
    default=gnome;gtk;
    org.freedesktop.impl.portal.InputCapture=niri-input;
    org.freedesktop.impl.portal.Clipboard=niri-input;
    org.freedesktop.impl.portal.RemoteDesktop=niri-kdeconnect;
  '';

  # See nixos-module.nix for the niri escape-keybind step -- it is identical
  # here and still has to be added to your niri config by hand.
}
