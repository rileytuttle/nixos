# keynomad: deskflow (and anything else that speaks the InputCapture /
# RemoteDesktop xdg-desktop-portal interfaces -- Synergy 3, Input Leap)
# actually working across machines running niri.
#
# niri implements neither portal backend itself (niri-wm/niri#821, #390), and
# whichever role a given machine plays can change -- today's deskflow server
# could be tomorrow's client if you move the keyboard. So this always
# installs both bridges rather than taking a server/client option: an unused
# D-Bus-activated backend costs nothing, and the alternative is a config flag
# you have to remember to flip every time you repoint the server.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.keynomad;
  niri-input-portal = pkgs.callPackage ./pkgs/niri-input-portal { };
  niri-kdeconnect-portal = pkgs.callPackage ./pkgs/niri-kdeconnect-portal { };
in
{
  options.services.keynomad = {
    enable = lib.mkEnableOption "keynomad (InputCapture + RemoteDesktop portal bridges for deskflow-on-niri)";

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open deskflow's TCP port (24800) for this host acting as a server.";
    };

    installDeskflow = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Install pkgs.deskflow as a system package.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = lib.optional cfg.installDeskflow pkgs.deskflow;
    networking.firewall.allowedTCPPorts = lib.optional cfg.openFirewall 24800;

    # Everything else (ScreenCast via Mutter's API, Access/Notification/Secret)
    # keeps whatever routing programs.niri.enable already set up;
    # xdg.portal.config.niri is an attrset, so this merges three keys into it
    # rather than replacing it.
    xdg.portal = lib.mkIf config.programs.niri.enable {
      extraPortals = [
        niri-input-portal
        niri-kdeconnect-portal
      ];
      config.niri = {
        "org.freedesktop.impl.portal.RemoteDesktop" = "niri-kdeconnect";
        "org.freedesktop.impl.portal.InputCapture" = "niri-input";
        "org.freedesktop.impl.portal.Clipboard" = "niri-input";
      };
    };

    # Both packages ship their own user unit, and xdg.portal puts them in
    # systemd.packages with their D-Bus service files in services.dbus.packages
    # -- so xdg-desktop-portal CAN activate whichever one a CreateSession
    # needs. That is not enough on its own, because of when it asks:
    # xdg-desktop-portal reads each backend's capability property once, at its
    # own startup, over a proxy created with DO_NOT_AUTO_START. A backend that
    # is merely activatable therefore answers 0, the value is cached for the
    # life of the session, and no PropertiesChanged ever corrects it (these
    # properties never change). The symptom is an interface that exists and
    # refuses everything:
    #
    #   org.freedesktop.portal.InputCapture  SupportedCapabilities  -> u 0
    #   org.freedesktop.portal.RemoteDesktop AvailableDeviceTypes   -> u 2
    #
    # against u 3 / u 3 when you ask the backends directly. deskflow reports
    # that as the same "CreateSession failed" you get with no backend at all.
    #
    # So both backends have to be running BEFORE the frontend starts. Hooked
    # to niri.service rather than graphical-session.target on purpose: that is
    # what keeps them out of a GNOME session on the same machine, where their
    # wlr-protocol assumptions do not hold and nothing routes to them anyway.
    # niri.service is Before=graphical-session.target and both units are
    # After= it, so the resulting order is niri -> backends -> portal.
    systemd.user.services = {
      niri-input-portal = {
        overrideStrategy = "asDropin";
        wantedBy = [ "niri.service" ];
        before = [ "xdg-desktop-portal.service" ];
        # Declaring a systemd.user.service at all makes NixOS write an
        # Environment=PATH= into the drop-in, which *replaces* the inherited
        # session PATH with coreutils/findutils/grep/sed/systemd. The backend
        # shells out to `niri msg --json outputs` to enumerate outputs, so
        # without niri on that PATH it exits 1 with "cannot talk to niri --
        # is this running inside a niri session?" and burns through its
        # restart limit. It only worked before because the unit came straight
        # from the package, with no PATH of its own to inherit over.
        path = [ config.programs.niri.package ];
      };
      niri-kdeconnect-portal = {
        overrideStrategy = "asDropin";
        wantedBy = [ "niri.service" ];
        # Upstream's unit omits this; without it there is nothing ordering the
        # backend after the compositor it talks to.
        after = [ "graphical-session.target" ];
        before = [ "xdg-desktop-portal.service" ];

        # These three have to go, and dropping them is what makes a deskflow
        # client work at all. deskflow is not sandboxed, so xdg-desktop-portal
        # hands the backend an empty app id; the backend then authorizes the
        # caller by resolving the session's D-Bus name to a pid and comparing
        # readlink("/proc/<pid>/exe") against the deskflow path baked in at
        # build time (NKCF_DESKFLOW_EXECUTABLE -- see the package).
        #
        # Reading another process's /proc/<pid>/exe returns EMPTY from inside a
        # mount namespace: the target's binary lives on a mount that is not the
        # one the sandboxed reader sees, so the kernel cannot render a path for
        # it. Each of PrivateTmp, ProtectSystem and ProtectHome is enough on its
        # own to create that namespace, and every weaker spelling fails too --
        # ProtectSystem=yes/full, ProtectHome=yes/tmpfs, PrivateMounts=no,
        # ProcSubset=all + ProtectProc=default were all measured empty. So the
        # authorization silently sees an empty path, rejects it, and deskflow
        # reports the generic "CreateSession failed".
        #
        # The symptom is specific and worth recognising: the SERVER captures at
        # the screen edge but the client never moves its pointer, and the
        # backend logs `refusing RemoteDesktop session for app id ""`.
        #
        # Everything that does not build a mount namespace stays (upstream's
        # NoNewPrivileges, RestrictSUIDSGID, RestrictAddressFamilies,
        # LockPersonality, MemoryDenyWriteExecute, SystemCallArchitectures) --
        # those were each confirmed harmless here.
        serviceConfig = {
          PrivateTmp = false;
          ProtectSystem = "no";
          ProtectHome = "no";
        };
      };
    };

    # NOT handled here, and it matters: the escape hatch for a stuck capture.
    # While a capture is active the keyboard is grabbed and the pointer is
    # locked, so nothing inside niri-input-portal can free it itself -- it has
    # to be a niri binding, because niri resolves its own bindings before
    # clients see them. Add this to your niri config (home-manager, since
    # that's where niri config lives, not this module):
    #
    #   binds {
    #       Mod+Shift+Escape allow-inhibiting=false {
    #           spawn "niri-input-portal" "--release";
    #       }
    #   }
    #
    # (Relies on niri-input-portal being on PATH, which it is once this
    # module's package is in environment.systemPackages/profile -- spell it
    # out as an absolute path instead if your niri `spawn` runs before PATH is
    # set up.) There is also a 15s idle timeout as a backstop
    # (NIRI_INPUT_PORTAL_IDLE_TIMEOUT), but do not rely on it alone.
  };
}
