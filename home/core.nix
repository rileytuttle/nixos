# Portable user environment: shell, git, editor config, CLI tools.
#
# MUST NOT assume NixOS. fw12, elitedesk and rt-dellpromax-24 (Ubuntu, nix as
# a plain package manager) all import this file. So: nothing here may
# reference a NixOS module, and identity (home.username / homeDirectory /
# stateVersion, and git's user.email) is deliberately left to the importing
# host or profile rather than set here -- those differ per machine and would
# collide.
{
  lib,
  pkgs,
  ...
}:

let
  # The scripts that survived the Configs cleanup, as derivations.
  scripts = import ../pkgs/scripts.nix { inherit pkgs; };
in
{
  # Git. Declared here in full rather than copied in as a ~/.gitconfig file:
  # home-manager writes programs.git to ~/.config/git/config, and git reads
  # ~/.gitconfig at *higher* precedence, so a copied file silently shadows
  # whatever is set here. One source, no shadowing.
  programs.git = {
    enable = true;
    # Equivalent to `git lfs install`, but declarative -- home-manager owns
    # ~/.config/git/config (a nix-store symlink), so running that command
    # directly fails with "Read-only file system" trying to write it there.
    lfs.enable = true;
    settings = {
      # No user.email here on purpose -- see the header. The personal hosts
      # get a global one from home/default.nix; rt-dellpromax-24 is a work
      # machine and deliberately has none, so git refuses to commit until the
      # repo at hand has been given an identity with
      #   git config user.email <address>
      # That refusal is the feature: it is a prompt, not a papercut, and it
      # is far cheaper than rewriting authorship after the fact.
      user.name = "Riley Tuttle";
      diff = {
        algorithm = "histogram";
        colorMoved = "plain";
        # Spelled mnemonicPreix in the old dotfiles/.gitconfig, which git
        # does not recognise and silently ignored. Fixed on the way in.
        mnemonicPrefix = true;
        renames = true;
      };
      help.autocorrect = "prompt";
      commit.verbose = true;
      core.editor = "kak";
      # `git dft <args>` -- structural diff for one invocation. See the
      # difftastic note below for why it is an alias and not diff.external.
      alias.dft = "-c diff.external=difft diff";
    };
  };

  # Diff viewers. Both are terminal tools -- no GUI, no X/Wayland dependency,
  # so they behave the same over ssh on every host that imports this file.
  #
  # delta is a *pager*: git still produces the diff and delta repaints it on
  # the way to the terminal, so `git diff`, `show`, `log -p` and `add -p` all
  # gain syntax highlighting with no change in how they are invoked.
  programs.delta = {
    enable = true;
    # Defaults to false in the pinned home-manager. Without it delta is only a
    # binary on PATH that git never calls.
    enableGitIntegration = true;
    options = {
      navigate = true; # n / N jump between files inside the pager
      line-numbers = true;
      side-by-side = true;
      hyperlinks = true;
    };
  };

  # difftastic compares syntax trees rather than lines, so a reindent or a
  # brace-wrap shows up as no change at all -- worth reaching for on a
  # refactor, slow and unhelpful on prose or very large files.
  #
  # Deliberately left without `git.enable`: that would set diff.external
  # globally, and home-manager asserts that only one of
  # delta/difftastic/diff-so-fancy may own the git integration. The `dft`
  # alias above opts in per command instead, leaving delta the default.
  programs.difftastic.enable = true;

  # CLI tools. GUI applications live in home/apps-personal.nix.
  home.packages = [
    scripts.shic
    scripts.sync-ipod
    scripts.git-clear
    scripts.comic2cbz
  ]
  ++ (with pkgs; [
    fzf
    glow
    iw
    jq
    opencode
    python3
    qrencode
    ripgrep
    tmux
    wl-clipboard
    xclip
  ]);

  home.file.".config/kak/kakrc".source = ../dotfiles/kakrc;
  home.file.".tmux.conf".source = ../dotfiles/tmux.conf;

  programs.bash = {
    enable = true;

    # shell aliases
    shellAliases = {
      gst = "git status";
      # numpy isn't installed as a package anywhere -- `nix run` builds the
      # calc app on demand (pkgs/scripts.nix), where its dependency on numpy
      # is actually declared, instead of needing it on every profile.
      calc = "nix run $HOME/nixos#calc";
      # One alias, either kind of host: `nixos-rebuild` only exists on a
      # NixOS system, so its presence on PATH is what picks the branch --
      # real NixOS gets a system rebuild, a plain-home-manager host (fw12,
      # elitedesk and rt-dellpromax-24 used to be Ubuntu like this) gets
      # `home-manager switch` instead, using the `user@host` attribute name
      # home-manager's own flake template uses (there's no NixOS
      # nixosConfigurations.<host> to collide with here).
      #
      # mkDefault because the flake path assumes the config lives at
      # ~/nixos: a host whose NixOS flake lives elsewhere (rt-dellpromax is
      # real NixOS now, but its flake is `~/havoc-nix-dotfiles`, a separate
      # repo -- see that repo's home/rebuild-alias.nix) overrides this whole
      # string with its own. A plain second definition of the same key would
      # conflict instead of overriding.
      rebuild = lib.mkDefault ''
        if command -v nixos-rebuild >/dev/null 2>&1; then
          sudo nixos-rebuild switch --flake $HOME/nixos#$(hostname)
        else
          home-manager switch --flake $HOME/nixos#$(whoami)@$(hostname)
        fi
      '';
      update = "nix flake update --flake $HOME/nixos";
    };

    # runs in every interactive shell (equivalent of .bashrc additions)
    initExtra = ''
      # better history
      HISTSIZE=10000
      HISTFILESIZE=20000
      HISTCONTROL=ignoreboth   # ignore duplicates and lines starting with space
      shopt -s histappend      # append rather than overwrite history

      # auto-correct minor cd typos
      shopt -s cdspell

      # a nice prompt - shows user@host:dir and git branch
      parse_git_branch() {
        git branch 2>/dev/null | sed -e '/^[^*]/d' -e 's/* \(.*\)/ (\1)/'
      }
      export PS1='\[\033[01;32m\]\u@\h\[\033[00m\]:\[\033[01;34m\]\w\[\033[00m\]\[\033[33m\]$(parse_git_branch)\[\033[00m\]\$ '

      # fzf keybindings if you have it installed
      export FZF_CTRL_R_OPTS="--layout=reverse"
      [ -f ~/.fzf.bash ] && source ~/.fzf.bash
      eval "$(${pkgs.fzf}/bin/fzf --bash)"
      # bind up arrow to search history by partial command
      bind '"\e[A": history-search-backward'
      # bind down arrow to search history by partial command
      bind '"\e[B": history-search-forward'

      # Shell functions (gb/gbd/gco via fzf-tmux) and completions. Sourced by
      # store path, so they need no checkout on disk to exist.
      source ${./git-scripts.sh}
      source ${./auto-completes.sh}
      alias gst="git status"

      # makes it so tab complete doesnt care about case 
      bind "set completion-ignore-case on"
      # makes it so the - and _ is same in tab completion
      bind "set completion-map-case on"
      # makes it so only single tab press will bring up completion options
      bind "set show-all-if-ambiguous on"

      # No ssh-agent/keychain line here on purpose. keychain used to run
      # right here, which meant every new terminal asked for the
      # ~/.ssh/id_ed25519 passphrase before doing anything with ssh at all --
      # and worse, the ssh-agent it started belonged to the terminal that
      # spawned it (gnome-terminal puts each shell in its own transient
      # vte-spawn-*.scope), so closing the last terminal window killed the
      # agent and the cache with it. Keys are now added on first real use by
      # AddKeysToAgent (home/default.nix) to the agent the desktop session
      # already runs for the whole login session -- gcr-ssh-agent.service,
      # $SSH_AUTH_SOCK=/run/user/$UID/gcr/ssh. One prompt per boot, at the
      # moment ssh is actually used. On a machine with no session agent,
      # `echo $SSH_AUTH_SOCK` comes back empty and there is nothing to cache
      # into; services.ssh-agent.enable in that host's profile is the fix.
    '';

    # runs only in login shells (equivalent of .bash_profile)
    profileExtra = ''
      export EDITOR="kak";
      export VISUAL="kak";
    '';
  };

  programs.fzf = {
    enable = true;
    defaultOptions = [ "--layout=reverse" ];
  };
}
