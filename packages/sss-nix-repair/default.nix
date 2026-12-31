{
  lib,
  writeShellApplication,
  nh,
  coreutils,
  findutils,
  gnugrep,
  gnused,
  gawk,
}:

writeShellApplication {
  name = "sss-nix-repair";

  # nix/nix-env/nix-store, like sudo below, resolve from the caller's PATH
  # instead of runtimeInputs: they must be the live system's configured
  # nix.package, not a nixpkgs copy pinned at this package's build time
  # (mismatched experimental features, stale versions after flake updates).
  runtimeInputs = [
    nh
    coreutils
    findutils
    gnugrep
    gnused
    gawk
  ];

  text = /* sh */ builtins.readFile ./sss-nix-repair.sh;

  meta = {
    description = "Guided Nix store repair workflow with generation triage and optional cleanup";
    homepage = "https://github.com/Bad3r/nixos";
    license = lib.licenses.mit;
    mainProgram = "sss-nix-repair";
    platforms = lib.platforms.linux;
  };
}
