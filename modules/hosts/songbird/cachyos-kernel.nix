/*
  CachyOS kernel integration for songbird.

  Nixpkgs does not currently package the CachyOS kernel, so the pinned overlay
  remains an input-specific dependency. Its flake input follows root nixpkgs
  to avoid a duplicate lock node, while no CachyOS substituter is configured
  here.
*/
{ inputs, ... }:
{
  configurations.nixos.songbird.module =
    { pkgs, ... }:
    {
      nixpkgs.overlays = [ inputs.nix-cachyos-kernel.overlays.pinned ];

      boot.kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-latest-lto.extend (
        _: prev: {
          kernel = prev.kernel.override {
            pname = "linux-cachyos-latest-lto-native";
            processorOpt = "native";
          };
        }
      );
    };
}
