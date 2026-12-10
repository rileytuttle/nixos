# Riley's personal-machine home-manager profile: identity plus the two
# layers. Thin on purpose -- the content lives in core.nix (portable) and
# apps-personal.nix (GUI), so another host can take one without the other.
{
  githubSshKeyPath,
  ...
}:

{
  imports = [
    ./core.nix
    ./apps-personal.nix
  ];

  home.username = "rileytuttle";
  home.homeDirectory = "/home/rileytuttle";
  home.stateVersion = "26.05";

  # Identity, same as the three options above it. core.nix sets everything
  # about git *except* who you are, because it is also imported by the work
  # machine, where commits should not silently go out under this address.
  programs.git.settings.user.email = "rileytuttle@gmail.com";

  # GitHub, using this machine's own deploy key -- generated and deployed
  # per host by clan's vars system (see hosts/*.nix
  # clan.core.vars.generators.github-ssh-key); githubSshKeyPath is that
  # generator's runtime path, passed in via each host's
  # home-manager.extraSpecialArgs in flake.nix. NOTE: home-manager's ssh
  # module manages the whole ~/.ssh/config file; if one already exists by
  # hand on a given machine, fold its contents in here before the first
  # rebuild after adding this.
  programs.ssh = {
    enable = true;

    # Add a key to the running agent the first time ssh actually uses it,
    # instead of up front in every shell (which is what the keychain line
    # removed from home/core.nix was doing). The agent is the desktop
    # session's own gcr-ssh-agent.service, so one passphrase prompt per boot
    # covers every terminal and GUI app until logout.
    #
    # extraOptionOverrides rather than settings."*": home-manager's
    # enableDefaultConfig already writes a `Host *` block containing
    # AddKeysToAgent no, and ssh takes the *first* value it obtains for an
    # option, so a second `Host *` later in the file would lose. Overrides are
    # written above every block, where they win.
    extraOptionOverrides.AddKeysToAgent = "yes";

    settings."github.com" = {
      IdentityFile = githubSshKeyPath;
      IdentitiesOnly = true;
    };
  };
}
