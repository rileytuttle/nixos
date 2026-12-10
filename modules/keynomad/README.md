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

(In this repo that bind lives in `home/niri-config.kdl`, so every host
taking that module already has it.)

## Verifying the whole thing

The two capability properties are the whole test -- run these in the niri
session:

```sh
busctl --user get-property org.freedesktop.portal.Desktop \
    /org/freedesktop/portal/desktop \
    org.freedesktop.portal.InputCapture SupportedCapabilities   # want: u 3

busctl --user get-property org.freedesktop.portal.Desktop \
    /org/freedesktop/portal/desktop \
    org.freedesktop.portal.RemoteDesktop AvailableDeviceTypes   # want: u 3
```

`u 3` is keyboard | pointer on both. Two ways this goes wrong, and they look
different:

- **`No such interface`** -- xdg-desktop-portal never found the backend's
  `.portal` file. On NixOS that shouldn't happen; on a non-NixOS host it's
  the `/usr/share` copy, so run `keynomad-portal-host-setup --check`.
- **`u 0` (InputCapture) or `u 2` (RemoteDesktop)** -- the interface is
  published but answers with *someone else's* capabilities, and deskflow
  reports it as the same `CreateSession failed` you get with no backend at
  all. This is a startup-order problem, not a routing one:
  xdg-desktop-portal reads each backend's capability property **once, at its
  own startup**, over a D-Bus proxy that will not auto-start the backend. A
  backend that is only *activatable* at that moment answers 0; the value is
  cached for the life of the session and nothing ever corrects it, because
  these properties genuinely never change.

  Ask a backend directly to see the difference -- `busctl --user
  get-property org.freedesktop.impl.portal.desktop.niri-input ...` with the
  `impl` interface name will say `u 3` while the frontend says `u 0`.

  Both modules fix this by starting the backends `WantedBy=niri.service` and
  `Before=xdg-desktop-portal.service`, so they're up before the frontend
  asks. If you hit it anyway, `systemctl --user restart
  xdg-desktop-portal.service` re-reads them and is enough for the session.

Third failure mode, which looks like neither of those -- `u 3` everywhere and
deskflow still dead:

- **the server captures at the screen edge but the client's pointer never
  moves**, and `journalctl --user -u niri-kdeconnect-portal` says
  `refusing RemoteDesktop session for app id ""`.

  deskflow is not sandboxed, so the frontend hands the backend an empty app
  id. The backend then authorizes by resolving the session's D-Bus name to a
  pid and comparing `readlink("/proc/<pid>/exe")` against the deskflow path
  baked in at build time. That readlink returns **empty** from inside a mount
  namespace -- the target's binary is on a mount the sandboxed reader does not
  have -- so authorization sees an empty path and refuses.

  `PrivateTmp`, `ProtectSystem` and `ProtectHome` each create that namespace on
  their own, and no weaker spelling avoids it (`ProtectSystem=yes`/`full`,
  `ProtectHome=yes`/`tmpfs`, `PrivateMounts=no`, `ProcSubset=all` +
  `ProtectProc=default` were all measured empty). nixos-module.nix turns all
  three off for this unit and keeps the rest of upstream's hardening.

  To confirm it directly, compare these two:

```sh
pid=$(pgrep -x deskflow-core)
readlink /proc/$pid/exe                         # the real path
systemd-run --user --pipe --wait -q -p ProtectSystem=strict \
    readlink /proc/$pid/exe                     # empty
```

## Relative mouse moves must be on

Once the portal side is right, there is one deskflow setting left, and with it
wrong the symptom looks like a portal problem again: the server captures at the
screen edge, the client logs `leaving screen`, and the pointer never lands.
deskflow's own log is what gives it away:

```
ei: Invalid device state 2 for a pointer rel event
ei: connection error: invalid device state 2 for a pointer rel event
```

That is libei refusing deskflow's own call -- a relative motion on a device
that was not in the emulating state -- and then dropping the connection, which
is why nothing moves.

**Enable "relative mouse moves" on the deskflow server.** The setting lives on
the server (the machine sending input), not on the client, and it has to be on
for this bridge. The backend advertises a relative pointer device and an
absolute one; deskflow routes buttons and scroll through the relative device
regardless, so that is the device that has to be the one it is emulating on.

## Open: the session only survives one crossing

Not solved. With everything above right, a deskflow client receives input --
once. After the first handover the RemoteDesktop session is gone and deskflow
has to be restarted to get another one; nothing re-creates it on its own.
That is why fw12 has `services.keynomad.enable = false` for now (see the
comment in hosts/fw12.nix).

Where to pick it up: the backend never pauses a device, so the session is
being torn down rather than suspended. Worth checking first whether the EIS
connection is dropped after the first `stop_emulating` (the backend handles
`EIS_EVENT_DEVICE_STOP_EMULATING` and `EIS_EVENT_CLIENT_DISCONNECT`), and
whether deskflow is expected to re-`Start` the portal session itself on the
next screen entry or is relying on one that it assumes stays open. Upstream
is a single commit with no issue tracker to check against.

## Packages

- `niri-input-portal` -- `InputCapture` + `Clipboard`, from
  [Qingswe/niri-input-portal](https://github.com/Qingswe/niri-input-portal)
  (pure Rust, no libei C dependency)
- `niri-kdeconnect-portal` -- `RemoteDesktop`, from
  [risenburn/niri-kdeconnect-fix](https://github.com/risenburn/niri-kdeconnect-fix)
  (C++/Qt6, bridges libei to niri's wlr virtual pointer/keyboard protocols)

Drop either one the day niri ships that portal itself.
