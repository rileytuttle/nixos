# modules/claude-access.nix
#
# A dedicated SSH identity for the Claude Code instances this config runs, so
# that what an agent can reach is a list declared in this repo rather than
# "everything rileytuttle can reach".
#
# Two halves, enabled independently per host, because the machine holding the
# key and the machine accepting it are not the same decision:
#
#   claudeAccess.generateKey = true;          # this host RUNS claude
#   claudeAccess.authorizeFrom = [ "fw12" ];  # this host is a TARGET
#
# Passwordless sudo for the agent account is a third, opt-in knob --
# claudeAccess.sudoCommands, empty by default. See its description; the short
# version is that a bare binary path is a blank cheque and several ordinary
# commands are root-equivalent no matter how narrowly they are worded.
#
# Usage (in a host file):
#
#   imports = [ ../modules/claude-access.nix ];
#   claudeAccess.generateKey = true;
#   claudeAccess.authorizeFrom = [ "fw12" ];
#
# On the key-holding side, clan's vars system generates the pair on the
# machine itself, so the private half never exists in this repo in plaintext
# -- only the sops-encrypted blob under
# vars/per-machine/<host>/claude-ssh-key/claude_ed25519/secret, same as the
# github deploy key in hosts/fw12.nix. The public half is committed in the
# clear, which is what lets the target side below read it at eval time.
#
# The key deliberately does NOT land in ~/.ssh and is NOT referenced from
# home/default.nix's programs.ssh settings. That is the point: if it were in
# the normal config, rileytuttle's own ssh would silently start offering it,
# and "which key did that connection use" stops being answerable. Claude
# reaches it by explicit path instead -- `ssh -i <path>`, or by mounting it
# into the container. Worth knowing that claude-container mounts neither
# ~/.ssh nor an agent socket by default (ssh_agent=0 in
# pkgs/claude-container/claude-container.sh), so the sandboxed agent has no
# ssh access whatsoever until something hands it this file, and `--mount-ro`
# is therefore the per-invocation on/off switch.
#
# REVOCATION, and its one sharp edge: removing a name from authorizeFrom and
# rebuilding drops the key from that host's authorized_keys. But that is a
# per-target change, not a central one -- the key keeps working on every host
# still listing it, and on any host that is powered off or unreachable until
# it is next deployed. For fw12-rack-headless that gap is small (it is meant
# to be up continuously); for a laptop it is not. If central, immediate
# revocation is what matters more than per-host declaration, Tailscale ACLs
# are the better tool and this module is the wrong shape.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.claudeAccess;

  # Where a host's committed public key lands. Note this reads from the repo
  # checkout, not from the target's own store -- the pubkey of *another*
  # machine is not otherwise knowable at eval time.
  pubKeyPath = host: ../vars/per-machine/${host}/claude-ssh-key/claude_ed25519.pub/value;

  # Guarded, because of a genuine chicken-and-egg: the file does not exist
  # until the key-holding host has been deployed once, and an unguarded
  # readFile would make every *target* fail to evaluate until then. A missing
  # key contributes no authorization rather than breaking the build -- so if
  # ssh is unexpectedly refused, check that the holder was deployed first.
  pubKeyOf =
    host:
    let
      p = pubKeyPath host;
    in
    if builtins.pathExists p then
      # Trailing newline has to come off or sshd sees a malformed line.
      [ (builtins.head (lib.splitString "\n" (builtins.readFile p))) ]
    else
      lib.warn
        "claude-access: no public key committed for '${host}' yet (deploy it once with claudeAccess.generateKey, then rebuild this host)"
        [ ];

  # restrict turns off agent/port/X11 forwarding and user-rc all at once and
  # stays off as new forwarding types are added upstream, which an explicit
  # no-* list would not. pty is added back because an agent driving an
  # interactive command needs a terminal; drop it to harden further.
  #
  # from= must include the LAN, and that is the opposite of what it looks
  # like it should be. tailscaled binds port 22 on the tailnet IP when
  # Tailscale SSH is on, so a connection to any tailnet spelling of a host is
  # answered by tailscaled and NEVER reaches sshd -- authorized_keys is not
  # consulted at all, and access is decided by the tailnet ACL instead. The
  # only path on which these key options bind is therefore the LAN. A
  # tailnet-only from= is self-defeating: measured on 2026-12-20, sshd logged
  #
  #   Authentication tried for claude-agent with correct key but not from a
  #   permitted host (host=192.168.1.12, required=100.64.0.0/10,...)
  #   error: Refused by key options
  #
  # while the tailnet attempt was granted by tailscaled without the key being
  # offered. The CGNAT ranges are kept anyway so this still does the right
  # thing if Tailscale SSH is ever turned off, but they are inert while it is
  # on.
  #
  # Consequence worth being clear about: these options govern the LAN path
  # only. Over the tailnet, whoever the Tailscale ACL admits can be
  # claudeAccess.user (or root) with no key at all. Narrowing that is an ACL
  # change in the Tailscale admin console, not something this repo can
  # express.
  keyOptions = ''restrict,pty,from="${lib.concatStringsSep "," cfg.allowedSources}"'';

  authorizedKeys = lib.concatMap (
    host: map (k: "${keyOptions} ${k}") (pubKeyOf host)
  ) cfg.authorizeFrom;

  # The agent account is needed by inbound ssh and by rawMode = "user". The
  # wrappers are all installed together so they can be compared, so "user"
  # counts as soon as rawWrappers is on, not only when it is the chosen mode.
  needAgentUser = cfg.authorizeFrom != [ ] || cfg.rawWrappers;

  claudeBin = "${pkgs.claude-code}/bin/claude";

  # setpriv over `systemd-run --scope`: one exec, no transient unit, and no
  # dependency on a user bus being up. The flag is a plain prctl, inherited by
  # every child and impossible to drop again.
  rawNnp = pkgs.writeShellScriptBin "claude-raw-nnp" ''
    exec ${pkgs.util-linux}/bin/setpriv --no-new-privs ${claudeBin} "$@"
  '';

  # No -i: the working directory has to survive, since the point is to run
  # against the repo you are standing in. That is also the catch -- the agent
  # account needs read access to it, hence claudeAccess.sharedGroup.
  rawUser = pkgs.writeShellScriptBin "claude-raw-user" ''
    exec /run/wrappers/bin/sudo -u ${cfg.user} -- ${claudeBin} "$@"
  '';

  rawPlain = pkgs.writeShellScriptBin "claude-raw-sudo" ''
    exec ${claudeBin} "$@"
  '';

  rawVariants = {
    nnp = {
      pkg = rawNnp;
      prog = "claude-raw-nnp";
    };
    user = {
      pkg = rawUser;
      prog = "claude-raw-user";
    };
    plain = {
      pkg = rawPlain;
      prog = "claude-raw-sudo";
    };
  };

  selected = rawVariants.${cfg.rawMode};

  # `claude-raw` re-execs whichever variant rawMode names rather than being a
  # copy of it, so `readlink -f` on the store path it runs names the mode you
  # are actually getting.
  rawDefault = pkgs.writeShellScriptBin "claude-raw" ''
    exec ${selected.pkg}/bin/${selected.prog} "$@"
  '';

  # `claude-help`: a cheat sheet of every claude* command on this host and
  # what each can reach. Generated from this config rather than written by
  # hand, so rawMode, the container's aliases/flags and the agent's sudo rules
  # it prints are the ones actually deployed.
  container = lib.attrByPath [
    "home-manager"
    "users"
    cfg.ownerUser
    "programs"
    "claude-container"
  ] { enable = false; } config;

  containerNames = lib.concatStringsSep ", " ((container.aliases or [ ]) ++ [ "claude-container" ]);

  yesNo = b: if b then "yes" else "no";

  sudoLine =
    if cfg.sudoCommands == [ ] then
      "no sudo at all"
    else
      "sudo only:\n" + lib.concatMapStrings (c: "                     ${c}\n") cfg.sudoCommands;

  containerSection = lib.optionalString container.enable ''
    SANDBOXED -- the default; reach for these first
      ${containerNames}
          Claude Code in a docker container over the directory you start it in.
          Files:   only the current dir (read-write, same path as on the host),
                   plus any --mount / --mount-ro you add. No ~/.ssh, no rest
                   of your home, ssh agent ${
                     if container.forwardSshAgent then "forwarded" else "NOT forwarded (--ssh-agent to add)"
                   }.
          Root:    root inside the container only; cannot touch the host.
          Network: yes (normal container networking).
          HOME:    ${
            if container.stateDir != null then container.stateDir else "~/.local/share/claude-container/home"
          }
                   (its own ~/.claude; login copied from yours on first run)
          nix:     own /nix volume; enters the repo's devShells.claude if any.
          GPU:     ${yesNo container.gpu}   skip-permissions by default: ${yesNo container.skipPermissions}
          Resumes the last conversation in that dir; --fresh for a new one.
          All flags: claude-container --help

  '';

  helpText = ''
    Claude Code commands on ${config.networking.hostName}
    =============================================

    ${containerSection}ON THE HOST -- no container, sees the real filesystem
      claude-raw         = ${selected.prog}  (claudeAccess.rawMode = "${cfg.rawMode}")

      claude-raw-nnp     runs as ${cfg.ownerUser}, under no-new-privileges.
                         Files: everything ${cfg.ownerUser} can read/write,
                                incl. ~/.ssh, ~/nixos, ~/.config.
                         Root:  NO. sudo/su/pkexec are refused by the kernel.

      claude-raw-user    runs as ${cfg.user}, a separate account (not wheel,
                         not docker). Its own HOME and its own /login.
                         Files: its own home, world-readable files, and dirs
                                shared via group ${
                                  if cfg.sharedGroup != null then cfg.sharedGroup else "(none set)"
                                }.
                                Not your home.
                         Root:  ${sudoLine}

      claude-raw-sudo    runs as ${cfg.ownerUser} with nothing taken away.
                         Files: everything ${cfg.ownerUser} can reach.
                         Root:  YES, through sudo, the same as you have.

    All of these run the same Claude Code build:
      ${pkgs.claude-code.version}
    Defined in: ~/nixos/modules/claude-access.nix, home/claude-container.nix
  '';

  claudeHelp = pkgs.writeShellScriptBin "claude-help" ''
    cat <<'EOF'
    ${helpText}EOF
  '';
in
{
  options.claudeAccess = {
    generateKey = lib.mkEnableOption ''
      a dedicated SSH keypair for Claude Code on this host, generated in place
      by clan vars. The private half is owned by claudeAccess.ownerUser and is
      reachable only by explicit path -- see the header
    '';

    authorizeFrom = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "fw12" ];
      description = ''
        Machine names whose Claude key may ssh into this host, as the
        dedicated claudeAccess.user account. Each name must be a host with
        claudeAccess.generateKey set, deployed at least once so its public
        key is committed. Remove a name and rebuild to revoke.
      '';
    };

    allowedSources = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "100.64.0.0/10"
        "fd7a:115c:a1e0::/48"
        "192.168.1.0/24"
      ];
      description = ''
        Source addresses the agent key is accepted from, written into the
        authorized_keys from= option. A leaked key is useless anywhere else.

        The LAN entry is the one that actually does anything while Tailscale
        SSH is enabled -- see the long note above keyOptions. It is
        site-specific (this is the home subnet); change it if the network
        moves. The two CGNAT/ULA entries are inert while Tailscale SSH is on
        and only matter if it is ever turned off.
      '';
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "claude-agent";
      description = ''
        The agent's own account -- used both by inbound ssh and by
        claude-raw in rawMode = "user". Deliberately not rileytuttle:
        the blast radius of the key should be this one account's
        permissions. Not in wheel, so sudo comes only from
        claudeAccess.sudoCommands below, never from group membership.
      '';
    };

    sudoCommands = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "/run/current-system/sw/bin/systemctl restart tdarr-node"
        "/run/current-system/sw/bin/systemctl status tdarr-node"
      ];
      description = ''
        Commands claudeAccess.user may run with passwordless sudo on this
        host. Empty means no sudo at all, which is the default and the only
        state that is clearly safe.

        These are sudoers Cmnd_Spec strings, written through literally, so
        argument pinning works -- and MATTERS, because a bare binary path
        allows that binary with ANY arguments:

          "''${systemctl}"                      # every systemctl verb: root
          "''${systemctl} restart tdarr-node"   # only that one invocation

        (Appending a literal empty-string argument in the sudoers sense means
        "this binary, no arguments at all" -- rarely what you want, but it is
        the tightest form available.)

        Avoid wildcards. `systemctl restart *` is not "restart one service",
        it is every unit on the box, and sudoers globs can match path
        traversal besides.

        Scoping buys less than it looks, because plenty of ordinary commands
        are root-equivalent once granted. Treat all of these as NOPASSWD:ALL
        however narrowly you word them:

          - nixos-rebuild, nh    runs arbitrary Nix-built code as root, and
                                 can rewrite THESE RULES on the next switch.
                                 (nh sudo-s for activation itself, so even
                                 unprivileged `nh os switch` needs a sudo rule
                                 -- and that rule is root.)
          - systemctl (unpinned) starting a unit runs whatever the unit says
          - docker / podman      a rootful daemon is root by construction;
                                 this is also why claudeAccess.user is kept
                                 out of the docker group above
          - anything writing /etc, /nix/var, or systemd unit directories
          - any interpreter (sh, python, nix) -- it just runs what it's told

        Related sharp edge: do not pin a command under
        /run/current-system/sw/bin if the agent can also rebuild this host.
        That path is a symlink into the current generation, so a rebuild
        changes what the allowlisted name resolves to. Point at a fixed
        /nix/store path when the command matters more than its convenience.

        These rules stand until the host is rebuilt without them -- except via
        claude-raw under rawMode = "nnp", where no sudo works at all (see
        rawMode). "Sometimes" is therefore either a redeploy, or a choice of
        which claude-raw you type.
      '';
    };

    ownerUser = lib.mkOption {
      type = lib.types.str;
      default = "rileytuttle";
      description = ''
        The human whose account runs claude locally and owns the private
        key. Also the account the claude-raw wrappers are installed into.
      '';
    };

    rawWrappers = lib.mkEnableOption ''
      the claude-raw family on this host: Claude Code run directly, no
      container. All three variants below get installed together so they can
      be compared side by side; rawMode only decides what bare `claude-raw`
      resolves to.

        claude-raw-nnp    runs as ownerUser under setpriv --no-new-privs
        claude-raw-user   runs as claudeAccess.user, a separate uid
        claude-raw-sudo   runs as ownerUser with nothing stripped

      This replaces the hand-rolled claude-raw that used to be duplicated,
      byte for byte, in hosts/fw12.nix and hosts/fw12-rack-headless.nix
    '';

    rawMode = lib.mkOption {
      type = lib.types.enum [
        "nnp"
        "user"
        "plain"
      ];
      default = "nnp";
      description = ''
        Which variant bare `claude-raw` points at. The other two stay
        available under their full names regardless.

        "nnp" -- setpriv --no-new-privs. The agent keeps ownerUser's full
        access to ownerUser's files, and the kernel refuses every privilege
        escalation for the whole process tree, irreversibly and inherited by
        children. sudo does not fail quietly, it refuses out loud:
        'The "no new privileges" flag is set, which prevents sudo from
        running as root.' Verified not to disturb nix (daemon socket), git or
        ssh. What it does break is exactly the escalation surface -- sudo,
        pkexec, su, mount, and newuidmap, that last one mattering only if
        claude-container is ever moved to ROOTLESS podman (rootful docker is
        unaffected).

        BUT: this blocks escalation, not access. The agent can still read,
        rewrite and delete anything ownerUser can -- this repo, ~/.ssh,
        ~/.config. It is not a sandbox and it is strictly weaker than
        claude-container. It guarantees one thing only: the agent cannot
        become root. It is also mutually exclusive with sudoCommands, since
        the allowlisted commands are sudo too.

        "user" -- sudo -u claudeAccess.user. A separate uid, so sudoCommands
        actually applies and the local agent is governed by exactly the same
        account as the inbound-ssh agent. The cost is real: that account
        cannot read ownerUser's home, so project directories need
        sharedGroup (below) plus a one-time `chgrp -R` and `chmod g+s`, and
        the agent has its own HOME, hence its own Claude credentials to log
        in once.

        "plain" -- what claude-raw did before this module existed. Inherits
        everything ownerUser has, which on a host granting ownerUser
        NOPASSWD:ALL (hosts/fw12-rack-headless.nix does) is unrestricted
        root.
      '';
    };

    sharedGroup = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "claude-shared";
      description = ''
        If set, a group that both ownerUser and claudeAccess.user join, so
        rawMode = "user" has a way to reach shared project directories.
        Deliberately only the group: which directories get shared is not
        something this module should decide, and tmpfiles rules over someone's
        home are a worse idea than a documented one-time

          chgrp -R <group> ~/project && chmod -R g+ws ~/project

        Leave null unless rawMode = "user" is actually in use.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.generateKey {
      clan.core.vars.generators.claude-ssh-key = {
        files."claude_ed25519".owner = cfg.ownerUser;
        files."claude_ed25519.pub".secret = false;
        runtimeInputs = [ pkgs.openssh ];
        script = ''
          ssh-keygen -t ed25519 -N "" -C "${config.clan.core.settings.machine.name} claude agent key" -f "$out"/claude_ed25519
        '';
      };
    })

    (lib.mkIf needAgentUser {
      users.users.${cfg.user} = {
        isNormalUser = true;
        description = "Claude Code agent (inbound ssh, and claude-raw-user)";
        # Only ever sharedGroup. Notably absent: wheel (sudo) and docker --
        # on a host with a rootful daemon, docker group membership is
        # root-equivalent, so adding it here would quietly undo the point of
        # keeping this account out of wheel.
        extraGroups = lib.optional (cfg.sharedGroup != null) cfg.sharedGroup;
        shell = pkgs.bashInteractive;
        # Empty whenever the account exists only for local claude-raw-user:
        # no authorizeFrom means nothing may ssh in as it.
        openssh.authorizedKeys.keys = authorizedKeys;
      };

      # A login account by necessity (isNormalUser: it needs a shell and a
      # HOME), but no human ever signs in as it, so keep it off the SDDM user
      # list. HideUsers is a plain string in SDDM's [Users] section; a second
      # module wanting to hide someone would have to merge into this one.
      services.displayManager.sddm.settings.Users.HideUsers = cfg.user;
    })

    (lib.mkIf (cfg.sudoCommands != [ ]) {
      # Catches the one way this option silently does nothing: sudo rules
      # naming an account that this host never creates, because it is not a
      # target. Without the assertion the rules land in sudoers, match no
      # one, and look like they are working.
      assertions = [
        {
          assertion = needAgentUser;
          message = ''
            claudeAccess.sudoCommands is set on this host, but neither
            authorizeFrom nor rawWrappers is, so the '${cfg.user}' account
            these rules target is never created here. Either authorize a host,
            enable rawWrappers, or drop the sudo rules.
          '';
        }
      ];

      # runAs is pinned to root rather than left at the ALL:ALL default: the
      # point is to allow specific commands, and "as any user including root"
      # quietly includes "as any OTHER user" too.
      security.sudo.extraRules = [
        {
          users = [ cfg.user ];
          runAs = "root";
          commands = map (c: {
            command = c;
            options = [ "NOPASSWD" ];
          }) cfg.sudoCommands;
        }
      ];
    })

    (lib.mkIf (cfg.sharedGroup != null) {
      users.groups.${cfg.sharedGroup} = { };
      users.users.${cfg.ownerUser}.extraGroups = [ cfg.sharedGroup ];
    })

    (lib.mkIf cfg.rawWrappers {
      # All three go in together, so they can be run against each other and
      # compared; rawMode only decides what the bare name resolves to.
      home-manager.users.${cfg.ownerUser}.home.packages = [
        rawDefault
        rawNnp
        rawUser
        rawPlain
        claudeHelp
      ];

      # Dropping privileges should not cost a password prompt every time.
      # This grants nothing new -- ownerUser is in wheel and can already
      # become any account -- it only takes the friction off the safer path.
      # It does chain (ownerUser -> agent -> sudoCommands), which is
      # acceptable precisely because wheel already exceeds anything the agent
      # account is allowed.
      security.sudo.extraRules = [
        {
          users = [ cfg.ownerUser ];
          runAs = cfg.user;
          commands = [
            {
              command = "ALL";
              options = [ "NOPASSWD" ];
            }
          ];
        }
      ];
    })
  ];
}
