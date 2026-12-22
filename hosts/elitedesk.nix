{
  config,
  pkgs,
  inputs,
  ...
}:

{
  # Pull in the hardware scan NixOS generated at install time
  imports = [
    ./elitedesk-hardware-configuration.nix
    ../modules/ssh.nix
    ../modules/tailscale.nix
    ../modules/mergerfs.nix
    ../modules/jellyfin-server.nix
    ../modules/remote-backup.nix
    ../modules/claude-access.nix
    inputs.sops-nix.nixosModules.sops
  ];

  networking.hostName = "elitedesk"; # whatever you want

  # See the longer note in hosts/fw12-rack-headless.nix: clan's default target
  # is "<machine>.clan", which resolves nowhere, and root@ is refused because
  # ../modules/ssh.nix sets PermitRootLogin = "no". Short name again -- it is
  # the only spelling in known_hosts here too.
  #
  # Untested against a live host: this box has been off for months (tailscale
  # last saw it 2026-09-07), so the first deploy that reaches it is also the
  # first test of this line.
  clan.core.networking.targetHost = "rileytuttle@elitedesk";

  # Claude on fw12 may ssh in, as the unprivileged claude-agent account
  # rather than rileytuttle. Remove this line and rebuild to revoke.
  claudeAccess.authorizeFrom = [ "fw12" ];

  # rileytuttle's GitHub SSH deploy key, generated and deployed through
  # clan's vars system -- see hosts/fw12.nix for the full explanation.
  # elitedesk never got a key under the old sops-nix flow, so this is
  # first-time setup, not a migration.
  clan.core.vars.generators.github-ssh-key = {
    files."github_ed25519".owner = "rileytuttle";
    files."github_ed25519.pub".secret = false;
    runtimeInputs = [ pkgs.openssh ];
    script = ''
      ssh-keygen -t ed25519 -N "" -C "${config.clan.core.settings.machine.name} github deploy key" -f "$out"/github_ed25519
    '';
  };

  services.remoteBackup = {
    enable = true;
    remoteHost = "mahi";
    remoteUser = "root";
    # TODO: write instructions on how to set up id_unraid_backup key.
    # or at least write down as much as you can of what was done here
    sshKeyFile = "/root/.ssh/id_unraid_backup";

    # Optional: point notifications wherever you like (ntfy, webhook, mail...)
    # notifyScript = pkgs.writeShellScript "notify" ''
    #   ${pkgs.curl}/bin/curl -s -H "Title: $1" -d "$2" https://ntfy.sh/your-topic-here
    # '';

    jobs = {
      # Deterministic placement: bypass the mergerfs pool, write straight
      # to one physical branch.
      tuttle_family_documents = {
        source = "/mnt/user/TuttleFamily";
        destination = "/mnt/storage/backup/TuttleFamily";
      };

      courtney_riley_photos = {
        source = "/mnt/user/CourtneyRileyPhotos";
        destination = "/mnt/storage/backup/CourtneyRileyPhotos";
      };

      books = {
        source = "/mnt/user/starr_media/media/books";
        destination = "/mnt/storage/starr_media/media/books";
      };

      library = {
        source = "/mnt/user/library";
        destination = "/mnt/storage/library";
      };
      movies = {
        source = "/mnt/user/starr_media/media/movies";
        destination = "/mnt/disk2/starr_media/media/movies";
        maxSize = "100G";
      };
      tv = {
        source = "/mnt/user/starr_media/media/tv";
        destination = "/mnt/disk3/starr_media/media/tv";
        maxSize = "100G";
      };
    };
  };

  nixpkgs.config.permittedInsecurePackages = [
    "electron-39.8.10"
    "intel-media-sdk-23.2.2"
  ];

}
