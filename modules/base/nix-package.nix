{ lib, ... }:
let
  polyModule =
    { pkgs, ... }:
    {
      # `latest` over `nix`: hosts take each CppNix release as nixpkgs ships it.
      nix.package = lib.mkDefault pkgs.nixVersions.latest;
    };
in
{
  flake.nixosModules.base = polyModule;
  flake.homeManagerModules.base = polyModule;
}
