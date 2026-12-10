# keynomad on fw12: finishing the deskflow client side

Handoff doc for whoever (human or Claude) is sitting at fw12 finishing this
up. Written 2026-12-10 after getting the deskflow **server** working on
rt-dellpromax; this is the matching checklist for fw12, which is the deskflow
**client** in this pair.

## Context, in case you're coming in cold

[deskflow](https://github.com/deskflow/deskflow) (Synergy 3's successor) lets
one keyboard/mouse control multiple machines over the network. On Wayland it
does this through two separate xdg-desktop-portal interfaces, and niri
implements neither on its own (niri-wm/niri#821, #390):

| Role | What it does | Portal it needs | Symptom without it |
|---|---|---|---|
| **server** (sends input) | captures local keyboard/mouse | `InputCapture` | `ERROR: failed to initialize input capture session, quitting: CreateSession failed` |
| **client** (receives input) | injects received keyboard/mouse | `RemoteDesktop` | `ERROR: failed to initialize remote desktop session: CreateSession failed` |

Both error messages look almost identical ("CreateSession failed") but name
different interfaces -- that's the tell for which one is actually missing.

`modules/keynomad` (this directory) packages a third-party backend for each
interface (`niri-input-portal` for InputCapture, `niri-kdeconnect-portal` for
RemoteDesktop) and a NixOS module that wires **both** in on **every** host,
regardless of which role that host plays today -- see `README.md` for why
(the short version: which machine holds the keyboard can change, and an idle
D-Bus-activated backend costs nothing).

rt-dellpromax is the server (`coreMode=2` in its `Deskflow.conf`) and was
crash-looping -- a brand new `deskflow-core` process every ~1s, never
reaching a listening socket -- because its `InputCapture` backend genuinely
didn't exist (`modules/deskflow.nix`, keynomad's predecessor, only ever
carried the RemoteDesktop half). That's fixed and verified as of this
writing: `deskflow-core server` holds a stable PID, `ss -tln` shows it
listening on `0.0.0.0:24800`, and `niri-input-portal`'s journal shows real
`InputCapture` sessions negotiating.

fw12 already had the RemoteDesktop half before today (`modules/deskflow.nix`
was already imported in `hosts/fw12.nix`), so the client side may just work.
This doc is the verification checklist to confirm that, plus what to check
if it doesn't.

## What should already be true on fw12

If you're reading this after a `git pull` + rebuild on fw12, confirm first:

```
grep -A2 "services.keynomad" ~/nixos/hosts/fw12.nix
```

Expect to see `services.keynomad.enable = true;` and the import of
`../modules/keynomad/nixos-module.nix` (not `../modules/deskflow.nix` --
that file no longer exists in this repo). If the import still says
`deskflow.nix`, the pull/rebuild didn't actually pick up the latest commit;
stop here and re-pull.

## Step 1 -- confirm the portal routing landed

```
cat /etc/xdg/xdg-desktop-portal/niri-portals.conf
```

Expect:

```
[preferred]
default=gnome;gtk
org.freedesktop.impl.portal.Access=gtk
org.freedesktop.impl.portal.Clipboard=niri-input
org.freedesktop.impl.portal.InputCapture=niri-input
org.freedesktop.impl.portal.Notification=gtk
org.freedesktop.impl.portal.RemoteDesktop=niri-kdeconnect
org.freedesktop.impl.portal.Secret=gnome-keyring
```

(Exact key order may differ; what matters is `RemoteDesktop=niri-kdeconnect`
and `InputCapture`/`Clipboard=niri-input` are present.)

Also confirm both binaries exist:

```
which niri-input-portal niri-kdeconnect-portal
```

If either `cat` or `which` comes back empty/missing, the rebuild didn't
actually activate -- check `systemctl status xdg-desktop-portal.service`
isn't masked, and that `nixos-rebuild switch` actually completed (no error
at the end, `nixos-rebuild list-generations` shows a new one).

## Step 2 -- restart the portal and check the capability fw12 needs

```
systemctl --user restart xdg-desktop-portal.service
sleep 1
busctl --user get-property org.freedesktop.portal.Desktop \
    /org/freedesktop/portal/desktop \
    org.freedesktop.portal.RemoteDesktop AvailableDeviceTypes
```

Expect `u 3` (keyboard | pointer). If it instead errors with "No such
interface," the backend never got picked up -- check
`journalctl --user -u xdg-desktop-portal -n 50` for which backends it
actually loaded, and re-check Step 1.

While you're at it, the InputCapture side should also report in (fw12 gets
both bridges even though it's not the server today):

```
busctl --user get-property org.freedesktop.portal.Desktop \
    /org/freedesktop/portal/desktop \
    org.freedesktop.portal.InputCapture SupportedCapabilities
```

Expect `u 3` here too.

## Step 3 -- add the niri escape keybind

While an InputCapture session is active, the keyboard is grabbed and the
pointer is locked -- nothing *inside* the backend can free it, because niri
resolves its own key bindings before any client sees them. This only matters
if fw12 ever ends up playing the server role, but it's cheap to add now:

```
mkdir -p ~/.config/niri
```

If `~/.config/niri/local.kdl` does not exist yet, create it:

```
cat > ~/.config/niri/local.kdl <<'EOF'
// Unmanaged, host-specific, scratch tweaks -- see home/niri-config.kdl's
// `include optional=true "local.kdl"`.

binds {
    Mod+Shift+Escape allow-inhibiting=false {
        spawn "niri-input-portal" "--release"
    }
}
EOF
```

If it already exists and already has a top-level `binds { ... }` block,
add the `Mod+Shift+Escape` entry *inside* that existing block instead of
writing a second one (niri will otherwise only honor one of them).

niri live-reloads `config.kdl` and its includes on save, so no restart is
needed. Verify later by pressing the combination during an active capture
and confirming `ForceRelease requested` shows up in
`journalctl --user -u niri-input-portal -f`.

## Step 4 -- actually connect

Launch deskflow on fw12 (if it's not already running) and point it at
rt-dellpromax:

- Server address: `rt-dellpromax` (or `192.168.1.33` if mDNS resolution is
  flaky -- it was intermittently unreachable earlier in this effort)
- Port: `24800`

First connection prompts to trust the server's TLS fingerprint on one or
both ends -- a one-time GUI dialog, nothing to script. If these two were
ever paired before (likely, since the client side predates this fix), the
fingerprint may already be trusted and it should just connect.

## Troubleshooting

**Deskflow still won't connect, no portal errors in the log:** this is no
longer a keynomad/portal problem -- check basic reachability
(`ping rt-dellpromax`, firewall on rt-dellpromax allows TCP 24800, which
`services.keynomad.openFirewall` (default `true`) should have handled), and
check the TLS/fingerprint pairing state in deskflow's own settings.

**`deskflow-core` crash-looping (new PID every ~1s in `ps aux | grep
deskflow-core` across two snapshots a few seconds apart):** means a portal
`CreateSession` call is still failing. Check
`journalctl --since "1 min ago" | grep -i portal` for which interface --
`InputCapture` vs `RemoteDesktop` -- and re-check Steps 1-2 for that specific
interface.

**`niri-kdeconnect-portal` rejects the caller / logs something about an
unrecognized caller path:** its security policy pins the authorized caller
to `${pkgs.deskflow}/bin/.deskflow-core-wrapped` from *this flake's*
nixpkgs (see `pkgs/niri-kdeconnect-portal/default.nix`'s
`NKCF_DESKFLOW_EXECUTABLE`). This only breaks if deskflow is run from
somewhere other than the `pkgs.deskflow` keynomad installs (e.g. a Flatpak,
or a manually-built binary) -- shouldn't apply here since `keynomad`'s
`installDeskflow` option (default `true`) is what puts `deskflow` on the
system in the first place, but worth knowing if it ever does.
