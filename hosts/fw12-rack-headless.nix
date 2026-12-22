{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

{
  imports = [
    ./fw12-rack-headless-hardware-configuration.nix
    ../modules/ssh.nix
    ../modules/tailscale.nix
    ../modules/docker.nix
    ../modules/claude-access.nix
    inputs.sops-nix.nixosModules.sops
  ];

  networking.hostName = "fw12-rack-headless";

  # Both halves here: this host runs its own claude-container (below), so it
  # holds a key of its own, and it also accepts fw12's. Being the one machine
  # that is meant to be up continuously, it is also the only target where
  # "remove the line and rebuild" revokes promptly -- see the revocation note
  # in ../modules/claude-access.nix.
  claudeAccess.generateKey = true;
  claudeAccess.authorizeFrom = [ "fw12" ];

  # `clan machines update` runs several separate sudo calls on this host
  # (copy the closure, set the profile, switch-to-configuration, ...), and
  # sudo's credential cache doesn't carry over between them -- each one is
  # its own ssh session -- so a password-required wheel account means
  # typing the password repeatedly per deploy. Scoped to rileytuttle only
  # (the deploy user), not the whole wheel group: reaching this host at all
  # already requires rileytuttle's SSH key, so this doesn't lower the bar
  # much, and it's the only account that ever deploys here.
  security.sudo.extraRules = [
    {
      users = [ "rileytuttle" ];
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  # rileytuttle's GitHub SSH deploy key, generated and deployed through
  # clan's vars system -- see hosts/fw12.nix for the full explanation.
  # This host never got a key under the old sops-nix flow, so this is
  # first-time setup, not a migration.
  clan.core.vars.generators.github-ssh-key = {
    files."github_ed25519".owner = "rileytuttle";
    files."github_ed25519.pub".secret = false;
    runtimeInputs = [ pkgs.openssh ];
    script = ''
      ssh-keygen -t ed25519 -N "" -C "${config.clan.core.settings.machine.name} github deploy key" -f "$out"/github_ed25519
    '';
  };

  # This is fw12's original mainboard -- 13th-gen Intel (Raptor Lake), i915
  # iGPU, no NPU -- pulled when fw12 itself moved to the Core Series 3 board
  # (see hosts/fw12.nix). Reused here headless in a server rack rather than
  # thrown out. The nixos-hardware module for it is pulled in by flake.nix.
  hardware.enableRedistributableFirmware = true;

  # Headless: no monitor plugged in, no desktop session to run. common.nix
  # turns xserver/sddm/plasma6 on unconditionally (fine for fw12 and
  # elitedesk, which both have a screen); override all three off here rather
  # than build and never use one.
  services.xserver.enable = lib.mkForce false;
  services.displayManager.sddm.enable = lib.mkForce false;
  services.desktopManager.plasma6.enable = lib.mkForce false;

  # No battery, lid, touchpad or Bluetooth peripherals on a board sitting in
  # a rack chassis on wall power -- none of fw12.nix's laptop power
  # management (TLP/thermald/sleep-hibernate/bluetooth/libinput/kdeconnect)
  # applies here.

  # Claude Code in a container, from home/claude-container.nix. Enabled here
  # rather than in the module because it needs a container runtime, and
  # ../modules/docker.nix (imported above) is what provides one on this host.
  #
  # runtime is left to auto-detect: docker is what is installed today, and the
  # tool handles a rootful daemon by dropping to this uid inside. If podman
  # ever lands here it gets picked up first, and then nothing has to chown.
  home-manager.users.rileytuttle.programs.claude-container = {
    enable = true;
    aliases = [
      "claude-c"
      "claude"
    ];
  };

  # Claude Code run directly on this host, outside the container above. The
  # wrappers live in ../modules/claude-access.nix; this used to be a
  # hand-rolled writeShellScriptBin duplicated byte for byte with
  # hosts/fw12.nix.
  #
  # "user" rather than fw12's "nnp", because this is the always-on server and
  # the two hosts want opposite defaults. The security.sudo.extraRules block
  # above hands rileytuttle NOPASSWD:ALL here for clan deploys, and the plain
  # and nnp variants both run AS rileytuttle -- so on this host "plain" is
  # unrestricted root, and even "nnp" keeps full read/write over
  # rileytuttle's home and the deploy key. Only the separate uid actually
  # narrows anything. All three are still installed; this is just which one
  # the bare name gets.
  claudeAccess.rawWrappers = true;
  claudeAccess.rawMode = "user";
  claudeAccess.sharedGroup = "claude-shared";
}
