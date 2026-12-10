# org.freedesktop.impl.portal.InputCapture backend for niri.
#
# niri speaks Mutter's ScreenCast, DisplayConfig, ServiceChannel,
# Shell.Introspect and Shell.Screenshot D-Bus APIs, but not
# org.gnome.Mutter.InputCapture -- so xdg-desktop-portal-gnome (which
# implements the InputCapture backend on top of that Mutter API) never
# publishes it under niri. The frontend interface is still there, it just
# reports SupportedCapabilities = 0, so a deskflow/Synergy/Input Leap server
# gets a refused CreateSession rather than "no such interface":
#
#   ERROR: failed to initialize input capture session, quitting: CreateSession failed
#
# This backend publishes the missing interface directly, built on Wayland
# protocols niri does support: wlr-layer-shell for the barrier surfaces,
# pointer-constraints and relative-pointer for the capture itself, and
# ext_data_control_manager_v1 for the clipboard. It runs its own EIS server
# (via the pure-Rust `reis` crate, so no libei C dependency) and hands the
# socket to the capturing application.
#
# This is the half a deskflow SERVER (sends input) needs. The mirror image --
# RemoteDesktop, for a deskflow CLIENT (receives input) -- is
# ../niri-kdeconnect-portal.
#
# Drop this package the day niri implements InputCapture itself -- tracking
# issue niri-wm/niri#821.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  wayland,
  libxkbcommon,
}:

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "niri-input-portal";
  version = "0-unstable-2026-10-20";

  src = fetchFromGitHub {
    owner = "Qingswe";
    repo = "niri-input-portal";
    rev = "49f82a63ca53b0137ad4eea08f4cd9d72642a22b";
    hash = "sha256-qk4A9KNU+b4U5lr9Pl4oVSasMDpw0BCwdV4b5vS1U5k=";
  };

  cargoHash = "sha256-UD9jSOyY+p7JbgvfzI1zcRisITFvjGoKWscvqzylldg=";

  nativeBuildInputs = [ pkg-config ];

  # wayland-client links libwayland-client at build time (it only dlopens it
  # with the `dlopen` feature, which smithay-client-toolkit does not enable).
  # smithay-client-toolkit adds libxkbcommon on top, for the keymap it hands
  # the EIS client.
  buildInputs = [
    wayland
    libxkbcommon
  ];

  # Upstream ships no cargo install hook for its data files -- install.sh does
  # it by hand, into /usr and $HOME. Do the same here, but into $out and with
  # the two hardcoded /usr/lib/niri-input-portal paths rewritten to the store.
  postInstall = ''
    install -Dm644 data/niri-input.portal \
      "$out/share/xdg-desktop-portal/portals/niri-input.portal"

    install -Dm644 data/org.freedesktop.impl.portal.desktop.niri-input.service \
      "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.niri-input.service"

    # Written to lib/ rather than share/ because nixpkgs' fixup hook moves
    # lib/systemd/user -> share/systemd/user and leaves a symlink behind, so
    # it ends up readable under both spellings either way.
    install -Dm644 data/niri-input-portal.service \
      "$out/lib/systemd/user/niri-input-portal.service"

    substituteInPlace \
      "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.niri-input.service" \
      "$out/lib/systemd/user/niri-input-portal.service" \
      --replace-fail /usr/lib/niri-input-portal "$out/bin/niri-input-portal"
  '';

  meta = {
    description = "InputCapture xdg-desktop-portal backend for niri, so deskflow/Synergy/Input Leap can act as a server";
    homepage = "https://github.com/Qingswe/niri-input-portal";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "niri-input-portal";
  };
})
