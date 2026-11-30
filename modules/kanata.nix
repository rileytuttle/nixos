{ pkgs, ... }:

{
  # Base kanata service: layout + device selection, usable on any host with
  # this i8042 keyboard path. fw12's lid-triggered pause/resume lives
  # separately in modules/kanata-tablet-watcher.nix -- import that alongside
  # this one only on convertibles. rt-dellpromax (via havoc-nix-dotfiles)
  # imports this file alone.

  environment.systemPackages = [
    pkgs.kanata # for `kanata --list`, to see what is grabbable
  ];

  services.kanata = {
    enable = true;
    keyboards = {
      keyboard = {
        # The internal i8042 keyboard. This list used to be dead config: a
        # `configFile = ../dotfiles/kanataconfig.kbd` line sat here, and per
        # the nixpkgs module a user-supplied configFile replaces the generated
        # one wholesale -- so `devices` was never consulted and the real pin
        # was a `linux-dev` line buried in the shared layout file. Now the
        # layout carries no defcfg and this list is what actually selects the
        # device. Confirmed via /proc/bus/input/devices on both fw12 and
        # rt-dellpromax that this path is their builtin keyboard.
        devices = [
          "/dev/input/by-path/platform-i8042-serio-0-event-kbd"
        ];

        # Layout only -- see the header of the file. The module wraps this in
        # a generated (defcfg ...) built from `devices` and `extraDefCfg`, and
        # because we are no longer bypassing that generation, the result is
        # also run through `kanata --check` at build time. A typo in the
        # layout is now a build failure instead of a dead keyboard.
        config = builtins.readFile ../dotfiles/kanataconfig.kbd;

        extraDefCfg = "process-unmapped-keys yes";

        # The unit is Type=notify and kanata prompts "press enter to exit" on
        # a normal exit, which a service has nobody to answer.
        extraArgs = [ "--no-wait" ];
      };
    };
  };

  # hardware.uinput.enable, the uinput group, boot.kernelModules and the
  # uinput udev rule were all spelled out here by hand. services.kanata
  # already does `hardware.uinput.enable = true`, and that module does the
  # rest -- so all of it was redundant. Likewise a SupplementaryGroups
  # override on kanata-keyboard.service: the module sets input+uinput itself,
  # and the service runs DynamicUser anyway.
}
