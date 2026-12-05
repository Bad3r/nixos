/*
  Package: cargo-xwin
  Description: Cargo wrapper that cross-compiles Rust to *-pc-windows-msvc using xwin, clang, and lld-link.
  Homepage: https://github.com/rust-cross/cargo-xwin
  Documentation: https://github.com/rust-cross/cargo-xwin#readme
  Repository: https://github.com/rust-cross/cargo-xwin

  Summary:
    * Downloads the Windows SDK on first use and configures the cross toolchain.
    * Wraps cargo build, check, test, and run for MSVC targets.

  Options:
    cargo xwin build --target x86_64-pc-windows-msvc: Build a Rust crate for Windows.
    cargo xwin run: Run the built binary through a configured runner such as Wine.
*/
{
  flake.nixosModules.apps.cargo-xwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.cargo-xwin.extended;
    in
    {
      options.programs.cargo-xwin.extended = {
        enable = lib.mkEnableOption "cargo-xwin";
        package = lib.mkPackageOption pkgs "cargo-xwin" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
}
