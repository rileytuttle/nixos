{
  description = "keynomad: InputCapture + RemoteDesktop xdg-desktop-portal bridges so deskflow (Synergy 3 / Input Leap) works on niri, on either end of the link";

  inputs.nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          niri-input-portal = pkgs.callPackage ./pkgs/niri-input-portal { };
          niri-kdeconnect-portal = pkgs.callPackage ./pkgs/niri-kdeconnect-portal { };
          default = self.packages.${system}.niri-input-portal;
        }
      );

      nixosModules.default = import ./nixos-module.nix;
      homeManagerModules.default = import ./home-manager-module.nix;
    };
}
