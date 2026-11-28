/*
  Package: rustup
  Description: Rust toolchain installer and manager.
  Homepage: https://www.rustup.rs/
  Documentation: https://rust-lang.github.io/rustup/
  Repository: https://github.com/rust-lang/rustup

  Summary:
    * Manages multiple Rust toolchains and provides wrappers for cargo, rustc, and related binaries.
    * Enables switching between channels (stable, beta, nightly) and managing cross-compilation targets.

  Options:
    show: Show active and installed toolchains or profiles.
    update: Update Rust toolchains and rustup.
    default: Set the default toolchain.
    target: Manage cross-compilation targets for a toolchain.
    component: Manage installed components for a toolchain.
    toolchain: Install, uninstall, or update Rust toolchains.
    run: Run a command in the environment of a toolchain.
*/
_:
let
  RustupModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.rustup.extended;
    in
    {
      options.programs.rustup.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable rustup.";
        };

        package = lib.mkPackageOption pkgs "rustup" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.rustup = RustupModule;
}
