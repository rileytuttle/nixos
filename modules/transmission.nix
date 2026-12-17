# modules/transmission.nix
{
  config,
  pkgs,
  lib,
  ...
}:

let
  # Kill-switch: refuse to start transmission at all unless tailscale is
  # currently routing through a Mullvad exit node, so a torrent client
  # never gets a chance to leak traffic over the raw ISP connection (e.g.
  # after a reboot where the exit node didn't come back, or someone
  # manually ran `tailscale set --exit-node=`). Mullvad's tailscale exit
  # nodes are always named under *.mullvad.ts.net -- that suffix is the
  # check, there is no separate "is this a mullvad node" flag in `tailscale
  # status`.
  #
  # Retries for a bit before failing: right after boot, tailscaled can take
  # a few seconds to reconnect and re-apply the exit node, and a check that
  # races that would abort transmission on every reboot even though the
  # exit node comes up fine a moment later.
  checkMullvadExitNode = pkgs.writeShellApplication {
    name = "check-mullvad-exit-node";
    runtimeInputs = [
      pkgs.tailscale
      pkgs.jq
    ];
    text = ''
      # `|| true` is load-bearing: writeShellApplication runs with `set -e`,
      # and `tailscale status` exits non-zero while the backend is still
      # Stopped/NeedsLogin -- i.e. exactly the boot-time case this loop
      # exists to wait out. Without the guard the script dies on the first
      # iteration and the retry never happens.
      status=""
      for _ in $(seq 1 15); do
        status="$(tailscale status --json 2>/dev/null || true)"
        if [ -n "$status" ] &&
           [ "$(jq -r '.BackendState // empty' <<<"$status" 2>/dev/null || true)" = "Running" ]; then
          break
        fi
        sleep 2
      done

      exit_node="$(jq -r '.Peer[]? | select(.ExitNode == true) | .DNSName // empty' <<<"$status" 2>/dev/null || true)"

      if [ -z "$exit_node" ]; then
        echo "transmission: no tailscale exit node is active -- refusing to start" >&2
        exit 1
      fi

      case "$exit_node" in
        *.mullvad.ts.net | *.mullvad.ts.net.)
          echo "transmission: exit node is $exit_node (mullvad) -- OK"
          ;;
        *)
          echo "transmission: active exit node is $exit_node, not mullvad -- refusing to start" >&2
          exit 1
          ;;
      esac
    '';
  };
in
{
  # Don't race tailscaled's own startup/reconnect -- see
  # checkMullvadExitNode above for why the check itself also retries.
  systemd.services.transmission = {
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
    serviceConfig = {
      ExecStartPre = [
        "${checkMullvadExitNode}/bin/check-mullvad-exit-node"
      ];

      # The ExecStartPre check above only runs once, at startup -- it does
      # nothing if the exit node drops out from under an already-running
      # transmission (tailscale reconnecting, switching nodes, a mullvad
      # hiccup). This is the kill switch for that case: the daemon may only
      # put packets on tailscale0, so the instant the exit node stops
      # carrying the default route its traffic has nowhere to go. No
      # polling, so no window to leak through.
      #
      # systemd implements this as a cgroup/skb BPF filter on ifindex,
      # re-attached on every start, which is why it replaced the equivalent
      # `iptables -m cgroup --path system.slice/transmission.service`
      # OUTPUT rules that used to live at the bottom of this file. Those
      # could not work here: xt_cgroup resolves the path to a struct cgroup
      # *when the rule is inserted*, but systemd only creates that cgroup
      # while the unit is running. So the rule failed outright whenever the
      # firewall was (re)started with transmission down -- at every boot,
      # since firewall.service comes up long before transmission, and on
      # `nixos-rebuild switch`, which stops the unit before reloading the
      # firewall ("RULE_APPEND failed (Invalid argument)" /
      # "xt_cgroup: invalid path, errno=-2"). Worse, when it did load it
      # pinned *that* cgroup object: a later transmission restart makes a
      # fresh cgroup at the same path, which the pinned rule no longer
      # matches, so the kill switch silently failed open.
      #
      # "lo" is required, not incidental: RPC is loopback-only and
      # modules/local-nginx.nix proxies 127.0.0.1:80 -> 127.0.0.1:9091, so
      # dropping it here would take the web UI down with it.
      RestrictNetworkInterfaces = "tailscale0 lo";
    };
  };

  # The RPC interface is deliberately loopback-only. It used to bind
  # 0.0.0.0 with the whitelist disabled, which was worse than it looked:
  # modules/tailscale.nix:10 puts tailscale0 in
  # networking.firewall.trustedInterfaces, and a trusted interface bypasses
  # the firewall entirely -- so the whole tailnet could reach the daemon no
  # matter what allowedTCPPorts said. Binding to loopback is the only thing
  # that actually closes that; the firewall cannot.
  #
  # Reaching the web UI is unaffected: modules/local-nginx.nix proxies
  # 127.0.0.1:80 ("transmission-local") -> 127.0.0.1:9091, and nginx itself
  # listens only on loopback, so both ends stay local. From another machine,
  # tunnel it:  ssh -N -L 9091:127.0.0.1:9091 fw12
  services.transmission = {
    enable = true;
    package = pkgs.transmission_4;

    user = "rileytuttle";
    group = "users";

    settings = {
      # rpc-bind-address is intentionally absent: nixpkgs already defaults
      # it to 127.0.0.1, so the safe value is the one you get by not
      # setting it. Likewise rpc-whitelist-enabled, whose default is on.
      rpc-authentication-required = true;
      rpc-username = "rileytuttle";
      # FIXME: rotate this. The previous value was committed to this repo,
      # which is public on GitHub, so it is burned and lives on in git
      # history regardless of what this line says now. Once the daemon is
      # loopback-only the password only guards against other local users,
      # but a value that is published is not a password.
      #
      # To keep it out of the (world-readable) Nix store entirely, use
      # services.transmission.credentialsFile -- a JSON file merged at
      # runtime, e.g. {"rpc-password":"..."} at an absolute path outside
      # the repo. Do NOT pass a Nix path literal (./secrets/foo.json):
      # the option is types.path, so that would copy the plaintext into
      # the store.
      rpc-password = "rileytuttle";
      rpc-port = 9091;

      download-dir = "/home/rileytuttle/transmission/";
      incomplete-dir = "/home/rileytuttle/transmission/.incomplete";
      incomplete-dir-enabled = true;

      peer-port = 51413;
      utp-enabled = true;
    };
    # downloadDirPermissions = "0775";
  };

  # # let your user actually access files the daemon owns
  # users.users.rileytuttle.extraGroups = [ "transmission" ];

  # Open the peer port only. The RPC port is no longer opened: dropping
  # `openRPCPort = true` removes the allowedTCPPorts entry it used to add
  # (it does nothing else), and there is nothing to open once RPC is on
  # loopback.
  networking.firewall.allowedTCPPorts = [ 51413 ];
  networking.firewall.allowedUDPPorts = [ 51413 ];
}
