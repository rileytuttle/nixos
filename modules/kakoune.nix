# Kakoune: editor, language servers and helper tools, all from nix.
#
# This used to build github.com/rileytuttle/kakoune from source for exactly two
# C++ patches: the old `select_line` behaviour on `x`, and a search prompt that
# defaults to the selection instead of the last search term. Both are plain
# config now (see the "line selection" and "search prompt" blocks in
# dotfiles/kakrc), so there is no fork to rebase and no local compile.
#
# The kakrc leans on what the editor's rc/ directory ships -- the splits are
# written against the generic windowing layer's niri module, for one. That
# used to mean a separate nixpkgs-kakoune lock running ahead of the system;
# the main nixpkgs has carried it since 2026-12, so a kakoune bump now comes
# with an ordinary `upgrade`.
#
# There are no plugins any more: fzf pickers, sudo saving and the OpenSCAD
# filetype are written directly in dotfiles/kakrc, and per-language smarts come
# from kakoune-lsp. No plug.kak, no `git clone` at editor startup, nothing
# living in ~/.config/kak/plugins.
#
# The package itself lives in pkgs/kakoune.nix so a standalone home-manager
# config (no NixOS modules) installs the identical build.
{ pkgs, ... }:

{
  environment.systemPackages = [
    # Brings fzf, ripgrep, file, kak-lsp and the language servers on kak's
    # PATH; see pkgs/kakoune.nix.
    (import ../pkgs/kakoune.nix { inherit pkgs; })
  ];
  environment.variables.EDITOR = "kak";
}
