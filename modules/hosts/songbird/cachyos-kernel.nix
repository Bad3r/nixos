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
    { lib, pkgs, ... }:
    {
      nixpkgs.overlays = [ inputs.nix-cachyos-kernel.overlays.pinned ];

      # Clang ThinLTO build tuned for x86-64-v3, which the Core Ultra 9 285K
      # supports. The latest variants schedule with EEVDF, not BORE; sched_ext
      # (scx-loader) replaces it while a BPF scheduler is loaded.
      boot.kernelPackages =
        let
          kernels = pkgs.cachyosKernels;
          # The overlay ships -x86_64-v3 builds for only some flavours.
          preferV3 =
            base:
            kernels."${base}-x86_64-v3"
              or (lib.warn "cachyos-kernel: ${base} has no x86_64-v3 variant; using the generic build"
                kernels.${base}
              );
        in
        preferV3 "linuxPackages-cachyos-latest-lto";
    };
}
