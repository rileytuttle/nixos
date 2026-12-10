# keynomad

niri implements neither the `InputCapture` nor the `RemoteDesktop`
xdg-desktop-portal interface (niri-wm/niri#821, #390), which is what breaks
deskflow / Synergy 3 / Input Leap on it in both directions:

- a deskflow **server** (captures and sends local input) needs
  `InputCapture` and gets `CreateSession failed` without it
- a deskflow **client** (receives and injects input) needs `RemoteDesktop`
  and gets the same failure, for the opposite reason

This flake packages a third-party backend for each interface and a module
that wires both in, so the same config works on a machine regardless of
which end of the link it ends up playing -- that can change (move the
keyboard, repoint the server) without touching Nix config.

## Use

Currently consumed by path (`path:/home/rileytuttle/nixos/modules/keynomad`)
until this is split into its own repo -- at that point only the input URL
changes.

NixOS:

```nix
{
  inputs.keynomad.url = "path:/home/rileytuttle/nixos/modules/keynomad";
  # ...
  imports = [ inputs.keynomad.nixosModules.default ];
  services.keynomad.enable = true;
}
```

Standalone home-manager (non-NixOS host):

```nix
{
  imports = [ inputs.keynomad.homeManagerModules.default ];
}
```

Either way, one manual step is left and nothing here can automate it: add an
escape binding to your niri config. While a capture is active the keyboard is
grabbed and the pointer is locked, so nothing *inside* the backend can free
it -- it has to be a niri binding, resolved before clients see the keys:

```kdl
binds {
    Mod+Shift+Escape allow-inhibiting=false {
        spawn "niri-input-portal" "--release"
    }
}
```

Verify it: press the combination and confirm `ForceRelease requested` shows
up in `journalctl --user -u niri-input-portal -f`.

## Packages

- `niri-input-portal` -- `InputCapture` + `Clipboard`, from
  [Qingswe/niri-input-portal](https://github.com/Qingswe/niri-input-portal)
  (pure Rust, no libei C dependency)
- `niri-kdeconnect-portal` -- `RemoteDesktop`, from
  [risenburn/niri-kdeconnect-fix](https://github.com/risenburn/niri-kdeconnect-fix)
  (C++/Qt6, bridges libei to niri's wlr virtual pointer/keyboard protocols)

Drop either one the day niri ships that portal itself.
