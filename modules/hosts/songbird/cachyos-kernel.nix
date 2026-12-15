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

      # Clang ThinLTO build tuned for x86-64-v3, which the Core Ultra 9 285K
      # supports. The latest variants schedule with EEVDF, not BORE; sched_ext
      # (scx-loader) replaces it while a BPF scheduler is loaded.
      boot.kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-latest-lto-x86_64-v3;
    };
}
