# shellcheck shell=bash
# The container's entrypoint. Runs as root, decides who should actually own
# the session, and execs the command.
#
# `cc_path` is injected by pkgs/claude-container/default.nix and holds the
# PATH from the image's own config. It has to be put back by hand:
# writeShellApplication prepends its runtimeInputs to PATH, and that prefix
# would otherwise be inherited by claude and shadow ~/.nix-profile -- the one
# directory that has to come first, since it is where Claude installs its own
# tools.
#
# CC_UID / CC_GID come from the wrapper:
#
#   0:0    the runtime is rootless, so container root is already the host user.
#          Nothing to do: root owns /nix, and workspace writes land as you.
#   N:M    the runtime is a rootful daemon, where container root is real root
#          and anything written into the bind-mounted workspace would come
#          back owned by root. Run as N:M instead -- which means /nix has to
#          belong to N:M too, hence the one-time chown below.
#
# shellcheck disable=SC2154 # cc_path above is the injected preamble, not a
# typo -- see the note on claude-container.sh for why a standalone shellcheck
# run (as .githooks does) can't see it.
set -euo pipefail

export PATH="$cc_path"

# The per-repo devShell, if the wrapper asked for one. Prepended to the
# command rather than entered here, so that it runs *after* the drop to the
# session user below -- nix writing to a store owned by that uid must not run
# as root, or it leaves root-owned paths behind. `cc_devshell_enter` is
# injected by default.nix, like `cc_path` above.
if [ -n "${CC_DEVSHELL:-}" ]; then
    set -- "$cc_devshell_enter" "$@"
fi

uid="${CC_UID:-0}"
gid="${CC_GID:-0}"
home="${HOME:-/home/claude}"

if [ "$(id -u)" = 0 ] && [ "$uid" != 0 ]; then
    # Some tools (git, ssh, nix itself) want to resolve the uid they run as.
    if ! grep -q "^[^:]*:x:$gid:" /etc/group; then
        printf 'claude:x:%s:\n' "$gid" >>/etc/group
    fi
    if ! grep -q "^[^:]*:x:$uid:" /etc/passwd; then
        printf 'claude:x:%s:%s:claude:%s:/bin/bash\n' "$uid" "$gid" "$home" >>/etc/passwd
    fi

    # Once per /nix volume, not once per run: the stamp lives in the volume.
    # With --ephemeral there is no volume and /nix is the image's overlay, so
    # this copies up the whole store every time -- which is why --ephemeral
    # is documented as the slow option on a rootful daemon.
    stamp=/nix/.claude-container-owner
    if [ "$(cat "$stamp" 2>/dev/null || true)" != "$uid:$gid" ]; then
        printf 'claude-container: giving /nix to %s:%s (once per store)\n' "$uid" "$gid" >&2
        chown -R "$uid:$gid" /nix
        printf '%s:%s\n' "$uid" "$gid" >"$stamp"
        chown "$uid:$gid" "$stamp"
    fi

    # CC_GROUPS is the wrapper's --gpu asking for the device's group to
    # survive the drop. --clear-groups is otherwise right: a container that
    # does not need a device has no business carrying root's groups around,
    # and docker's own --group-add would do exactly that.
    if [ -n "${CC_GROUPS:-}" ]; then
        exec setpriv --reuid "$uid" --regid "$gid" --groups "$CC_GROUPS" -- "$@"
    fi

    exec setpriv --reuid "$uid" --regid "$gid" --clear-groups -- "$@"
fi

exec "$@"
