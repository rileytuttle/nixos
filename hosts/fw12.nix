{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

{
  # Pull in the hardware scan NixOS generated at install time
  imports = [
    ./fw12-hardware-configuration.nix
    ../modules/kanata.nix
    ../modules/kanata-tablet-watcher.nix
    ../modules/ssh.nix
    ../modules/tailscale.nix
    ../modules/kde.nix
    ../modules/transmission.nix
    ../modules/steam.nix
    ../modules/nzbget.nix
    ../modules/bambustudio.nix
    ../modules/keynomad/nixos-module.nix
    ../modules/local-nginx.nix
    ../modules/android-tools.nix
    ../modules/usbmuxd.nix
    ../modules/niri.nix
    ../modules/smart-sleep.nix
    ../modules/memwatch.nix
    ../modules/claude-access.nix
    ../modules/docker.nix
    ../modules/kicad.nix
    ../modules/tdarr-node.nix
    inputs.bluetooth-keyboard-emulator.nixosModules.default
    inputs.sops-nix.nixosModules.sops
  ];

  networking.hostName = "fw12"; # whatever you want

  # Set for consistency with the other two hosts, and so this laptop can be
  # deployed *from* somewhere else. It is not used by the normal path: fw12 is
  # rebuilt locally with `nixos-rebuild switch --flake .#fw12`, which never
  # reads this option.
  #
  # Nothing to do with fw12 having more than one account. This is the single
  # login clan deploys *as*, not a per-user setting: courtneycooke has no
  # wheel (see her users.users block below), so she cannot sudo or
  # switch-to-configuration and could never be a deploy identity. rileytuttle
  # is named here because it is the account with wheel and an authorized key,
  # not because it is the primary user.
  #
  # Untested: no client currently has fw12's own host key in known_hosts (not
  # even fw12 itself -- you do not normally ssh to your own box), so the first
  # remote deploy needs the key accepted once.
  clan.core.networking.targetHost = "rileytuttle@fw12";

  # rileytuttle's GitHub SSH deploy key, generated and deployed through
  # clan's vars system (replaces the old sops.secrets.github_ssh_key --
  # see git history). The public half is not secret, so it's readable
  # straight out of the repo at
  # vars/per-machine/fw12/github-ssh-key/github_ed25519.pub/value for
  # pasting into GitHub. The path below feeds home/default.nix's ssh
  # config via home-manager.extraSpecialArgs in flake.nix.
  clan.core.vars.generators.github-ssh-key = {
    files."github_ed25519".owner = "rileytuttle";
    files."github_ed25519.pub".secret = false;
    runtimeInputs = [ pkgs.openssh ];
    script = ''
      ssh-keygen -t ed25519 -N "" -C "${config.clan.core.settings.machine.name} github deploy key" -f "$out"/github_ed25519
    '';
  };

  # WiFi is handled by NetworkManager (already enabled in common.nix)
  # but laptops often need firmware
  hardware.enableRedistributableFirmware = true;

  # This laptop is where Claude Code actually runs, so it holds the agent's
  # private key; nothing sshes *into* it as the agent, hence no
  # authorizeFrom. See ../modules/claude-access.nix for how the key is
  # reached (explicit path only -- it is not in ~/.ssh).
  claudeAccess.generateKey = true;

  # The Core Series 3 iGPU (8086:fd80) has no i915 PCI id -- only xe claims
  # it. nixos-hardware's default here is i915, which means stage 1 loads a
  # driver that can never bind and KMS waits for udev in stage 2.
  # hardware.cpu.intel.npu.enable for this board's NPU (8086:fd3e) comes
  # from the generated hardware config, not from here.
  hardware.intelgpu.driver = "xe";

  # Track the newest kernel rather than the 6.18 series nixpkgs defaults to,
  # for the xe resume path on this board. Resuming from s2idle wedges the
  # machine outright every week or two: the journal's last line is
  # `PM: suspend entry (s2idle)` with no matching `PM: suspend exit` (8 of
  # the last 20 boots), so the resume never gets far enough to log a line and
  # only a hard reset recovers it. The panel lights up on a garbage
  # framebuffer -- solid maroon -- which puts it in the display engine: it
  # came back, the GPU did not. That is consistent with a hang in xe's
  # resume callback blocking the rest of dpm_resume, and nothing else on
  # this board is a plausible candidate.
  #
  # Staying on the default would not help: it is 6.18.x, the same series
  # that is wedging, and the patch bumps inside it carry no xe display work.
  # Note this also means a kernel regression arrives as a routine
  # `nix flake update` -- roll back by generation and pin a version here if
  # that happens.
  #
  # Unrelated to the hang but worth recording while chasing it: this board
  # never reaches S0ix at all. Every residency line from
  # modules/smart-sleep.nix reads last_hw_sleep=0, including a 46-hour
  # sleep, so "suspended" is really just screen-off with the CPU idling.
  # That is a separate problem (see the s0ix-residency unit) and bumping
  # the kernel is not expected to fix it.
  boot.kernelPackages = pkgs.linuxPackages_latest;

  # Keep the DDR5 SPD hub out of the resume path. spd5118 fails resume with
  # -ENXIO on this board on every single s2idle cycle:
  #
  #   spd5118 15-0050: Failed to write b = 0: -6
  #   spd5118 15-0050: PM: dpm_run_callback(): spd5118_resume returns -6
  #
  # Nothing actually breaks -- the machine resumes fine, and the only thing
  # lost by blacklisting is the DIMM temperature sensor. The reason to do it
  # anyway is that /sys/power/suspend_stats holds exactly ONE last_failed_dev,
  # so a device that fails on every resume permanently masks any other device
  # that fails. That matters here specifically because the thing being chased
  # is a resume hang (see kernelPackages above), and this was sitting in the
  # one slot that would otherwise name a more interesting culprit.
  #
  # Known issue on this exact model rather than anything local: reported on
  # the Framework forum across 6.15.7-7.2.11 (same spd5118 -6, alongside an
  # eDP panel that is sometimes not re-powered after s2idle) and in kernel
  # bugzilla #219721, with hwmon maintainer Guenter Roeck pointing at the
  # detect path, CONFIG_SENSORS_SPD5118_DETECT, as what instantiates it. The
  # upstream fix is "hwmon: spd5118: Do not fail resume on temporary I2C
  # errors", reported as landing in 7.4 -- reported, not verified, which is
  # what the warning below exists for.
  #
  # A blacklist is silent by nature: it suppresses the symptom and then gives
  # no signal when the fix arrives upstream, so the workaround quietly
  # outlives its reason. Hence the tripwire. Once the kernel is new enough
  # that the fix should be present, every rebuild prints a reminder. To act on
  # it: drop these lines, rebuild, suspend and resume once, then read
  # /sys/power/suspend_stats/last_failed_dev -- if it is empty or absent, the
  # fix landed and this can stay gone.
  boot.blacklistedKernelModules =
    lib.warnIf (lib.versionAtLeast config.boot.kernelPackages.kernel.version "7.4")
      "fw12: kernel ${config.boot.kernelPackages.kernel.version} should contain the spd5118 resume fix. Try removing boot.blacklistedKernelModules in hosts/fw12.nix, then check /sys/power/suspend_stats/last_failed_dev after one suspend/resume."
      [ "spd5118" ];

  # Suspend first, then hibernate to disk once the battery is actually at
  # risk. There is no choice to make about *which* suspend: this mainboard
  # has no S3 at all -- /sys/power/mem_sleep offers only s2idle, and
  # /proc/acpi/wakeup lists S4 (never S3) against every wake device. So
  # "suspend" here always means s2idle, i.e. hardware S0ix, and
  # mem_sleep_default=deep would be a no-op. Nothing to set for that;
  # MemorySleepMode is deliberately left unset because s2idle is the only
  # value the kernel would accept anyway.
  #
  # The hand-off to hibernate is battery-driven rather than on a short
  # timer. With a battery present, systemd arms the ACPI _BTP low-battery
  # alarm first and uses HibernateDelaySec only as an additional, earlier
  # deadline -- whichever fires first (systemd-sleep.conf(5)). This battery
  # does support _BTP (/sys/class/power_supply/BAT1/alarm is populated, at
  # ~10% of charge_full), so the alarm is the mechanism that normally wins.
  #
  # HibernateOnACPower = false is the point of the pair: docked on AC it
  # stays in S0ix indefinitely and never writes a 15G image, and the 2h
  # countdown only starts once AC is unplugged. That option is documented
  # as having no effect unless HibernateDelaySec is also set, which is why
  # the delay stays here instead of being dropped for the default.
  #
  # Every way of getting here (lid, DMS power menu, DMS idle timeout) goes
  # through `smart-sleep suspend-then-hibernate`, which closes Bitwarden
  # first -- its secret memory blocks hibernation kernel-wide. See
  # modules/smart-sleep.nix.
  systemd.sleep.settings.Sleep = {
    # Fallback list: "platform" needs ACPI to have registered
    # hibernation_ops, and systemd falls through to "shutdown" by itself if
    # it didn't. `cat /sys/power/disk` shows what the kernel actually
    # offers (it reads "[disabled]" whenever hibernation is unavailable).
    HibernateMode = "platform shutdown";
    HibernateDelaySec = "2h";
    HibernateOnACPower = false;
  };

  # Power management
  boot.resumeDevice = "/dev/disk/by-uuid/bcddfcc6-5946-4b9d-b288-904520de5ac0";

  # DMS power-menu actions. The idle/lock/suspend timeouts themselves live
  # in home/dank-material-shell.nix (shared with other DMS hosts) -- this is
  # just the fw12-specific override that routes suspend/hibernate through
  # smart-sleep instead of DMS's own systemctl calls.
  #
  # This is also why batterySuspendBehavior stays "Suspend" (0) rather than
  # DMS's own "Suspend then Hibernate": that DMS-native behavior calls
  # systemctl directly on timeout and ignores customPowerActionSuspend
  # entirely, which would skip closing Bitwarden before hibernating.
  home-manager.users.rileytuttle.programs.dank-material-shell.settings = {
    customPowerActionSuspend = "smart-sleep suspend-then-hibernate";
    customPowerActionHibernate = "smart-sleep hibernate";
  };

  # Pin DMS to dark, always. The light/dark switch is actually read from
  # DankMaterialShell's live session.json (SessionData.isLightMode), not
  # from the `settings.theme` key above -- that key has no corresponding
  # entry in DMS's settings schema and is a no-op. Managing `session` here
  # makes home-manager own session.json as a store symlink, so DMS can no
  # longer persist runtime session state (DND, per-monitor wallpaper, etc)
  # across restarts -- it handles that read-only case gracefully
  # (onSaveFailed), which is why this is safe to do.
  home-manager.users.rileytuttle.programs.dank-material-shell.session = {
    isLightMode = false;
    themeModeAutoEnabled = false;
  };

  # Local docker registry on the network (no TLS), so pulls/pushes to it
  # aren't rejected for lacking HTTPS.
  virtualisation.docker.daemon.settings."insecure-registries" = [
    "192.168.1.12:5050"
  ];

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

    # This laptop's iGPU (xe, configured above) for GL in the container, which
    # in practice means openscad's offscreen PNG renders in
    # ~/assorted_3d_model_projects. Rootful docker here, so the daemon grants
    # the device's group and `render` membership for rileytuttle is not needed
    # -- see the option's description. Software rendering already works, so
    # this is only ever a speedup; turn it off and nothing breaks.
    gpu = true;
  };

  # Claude Code run directly on this host, outside the container above. Still
  # named away from `claude`/`claude-c` so the sandboxed path stays the
  # default. The wrappers themselves now live in ../modules/claude-access.nix
  # -- this used to be a hand-rolled writeShellScriptBin duplicated byte for
  # byte with hosts/fw12-rack-headless.nix.
  #
  # nnp: this is the interactive laptop, where claude-raw is reached precisely
  # because it needs to see the real filesystem, so the separate-uid variant
  # would be in the way. No-new-privileges costs nothing here and still means
  # the agent cannot sudo. claude-raw-user and claude-raw-sudo are installed
  # alongside for comparison.
  claudeAccess.rawWrappers = true;
  claudeAccess.rawMode = "nnp";
  claudeAccess.sharedGroup = "claude-shared";

  services.power-profiles-daemon.enable = false;
  services.thermald.enable = true;

  # Better battery life with TLP (alternative to power-profiles-daemon)
  services.tlp.enable = true;

  # Touchpad
  services.libinput.enable = true;

  # Bluetooth
  hardware.bluetooth.enable = true;
  # services.blueman.enable = true;

  # Thunderbolt device authorization. The domain runs at security=user, so the
  # PCIe tunnel (and with it the dock's USB hub) stays down until something
  # authorizes the device -- DP tunneling comes up regardless, which is why a
  # dock looks "half working". boltd does the authorizing and remembers
  # enrolled docks; it also pulls in the plasma-thunderbolt KCM.
  services.hardware.bolt.enable = true;

  # Screen brightness control
  users.users.rileytuttle.extraGroups = [
    "video" # needed for light
    "dialout"
  ];

  # Lets the work laptop (a separate flake/repo) ssh in as rileytuttle with
  # no password and no ssh-copy-id -- a public key is not a secret, so it's
  # just declared here instead of going through sops-nix/clan vars like the
  # github deploy key above does.
  users.users.rileytuttle.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID1lIP9RTF157uUhWcJesJqetY3DU14S+INaSgQWcxk8 riley.tuttle@havocai.com"
  ];

  # Second account on this laptop: Courtney, a plain Plasma desktop user.
  # Declared here rather than in modules/common.nix because that file is
  # shared with elitedesk, and this account only belongs on the laptop.
  #
  # No "wheel": this is not an admin account, so no sudo and no
  # nixos-rebuild. The other groups are what a desktop session actually
  # needs -- networkmanager to pick a WiFi network without a polkit prompt
  # for a password they do not have, video/audio for the seat.
  #
  # No password here on purpose. Passwords on this host are imperative
  # (mutableUsers stays at its default of true and nothing in this repo
  # sets hashedPassword), which keeps hashes out of a public git repo --
  # set it once with `sudo passwd courtneycooke` after the first switch.
  users.users.courtneycooke = {
    isNormalUser = true;
    description = "Courtney Cooke";
    extraGroups = [
      "networkmanager"
      "video"
      "audio"
    ];
  };

  # Laptop-only packages
  environment.systemPackages = with pkgs; [
    powertop
    acpi
    gnome-power-manager
    chromium
  ];

  nixpkgs.config.permittedInsecurePackages = [
    "electron-39.8.10"
  ];

  programs.kdeconnect.enable = true;

  # deskflow on niri -- see modules/keynomad, which replaced
  # modules/deskflow.nix: that only carried the RemoteDesktop half (client
  # role), keynomad adds the InputCapture half too, so this host can take
  # either role without a config change when the keyboard moves.
  #
  # Parked (2026-12-10), not abandoned. Everything on the portal side is
  # fixed and the client does receive input now, but only for one crossing:
  # after the first handover the session is gone and deskflow has to be
  # restarted to get another one, which is more friction than sharing a
  # keyboard is worth. The module and its findings are kept intact --
  # flipping this back to true is the whole re-enable, and
  # modules/keynomad/README.md has the open symptom written down.
  #
  # Note this also drops pkgs.deskflow from the system (installDeskflow
  # defaults true but only applies when enabled). Add `deskflow` to
  # environment.systemPackages above if the binary is wanted without the
  # portal bridges.
  services.keynomad.enable = false;
}
