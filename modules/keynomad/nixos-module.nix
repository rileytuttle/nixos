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

    # Nothing else to wire up: both packages ship their own user unit,
    # xdg.portal puts them in systemd.packages and their D-Bus service files
    # in services.dbus.packages, so xdg-desktop-portal activates whichever one
    # a given CreateSession actually needs.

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
