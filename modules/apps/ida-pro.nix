/*
  Package: ida-pro
  Description: Hex-Rays IDA Pro disassembler and decompiler with IDA Assist, packaged by ida-nix.
  Homepage: https://hex-rays.com/ida-pro
  Documentation: https://docs.hex-rays.com/
  Repository: https://github.com/Bad3r/ida-nix

  Summary:
    * Installs `idapro-sandbox`, `idat`, `ida-mcp`, and `ida-sandbox`, each running in a bubblewrap sandbox, plus `idapro` (IDA with the IDA Assist plugin) and `assist-mcp`, which run unsandboxed because the IDA Assist plugin accepts its MCP bridge only from its own user namespace.

  Notes:
    * Every vendor file is a `requireFile` source: run `scripts/ida-setup` from the ida-nix repository once per machine to add them to the Nix store and install the license.
    * The vendor files are build-time inputs, which garbage collection deletes under `keep-outputs = false`; activation roots the package's `vendorSources` under `/nix/var/nix/gcroots/ida-pro-vendor` so a later rebuild of the package still finds them.
    * The package comes from the ida-nix flake output, which carries its own unfree allowlist.
*/
{ inputs, ... }:
let
  IdaProModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."ida-pro".extended;

      gcrootDir = "/nix/var/nix/gcroots/ida-pro-vendor";
      # Without the string context the roots add no vendor file to the system
      # closure or to a cache it is pushed to; the files are not
      # redistributable. bochs-windows is in the closure anyway, as a runtime
      # reference of ida-sandbox. A root to a missing path is ignored.
      vendorPaths = lib.optionals cfg.enable (
        map (src: builtins.unsafeDiscardStringContext "${src}") cfg.package.vendorSources
      );
      vendorNames = map baseNameOf vendorPaths;
    in
    {
      options.programs."ida-pro".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable IDA Pro.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.ida-nix.packages.${pkgs.stdenv.hostPlatform.system}.ida-pro;
          defaultText = lib.literalExpression "inputs.ida-nix.packages.\${pkgs.stdenv.hostPlatform.system}.ida-pro";
          description = "The IDA Pro package to use.";
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.enable {
          environment.systemPackages = [ cfg.package ];
        })
        {
          # Unconditional, so a host that turns the app off drops its roots.
          system.activationScripts."ida-pro-vendor-gcroots" = {
            supportsDryActivation = true;
            text = ''
              if [ "''${NIXOS_ACTION:-}" != dry-activate ]; then
                root=${lib.escapeShellArg gcrootDir}
                keep=${lib.escapeShellArg " ${lib.concatStringsSep " " vendorNames} "}
                mkdir -p "$root"
                ${lib.concatMapStrings (path: ''
                  ln -sfnT ${lib.escapeShellArg path} "$root"/${lib.escapeShellArg (baseNameOf path)}
                '') vendorPaths}
                for link in "$root"/*; do
                  [ -L "$link" ] || continue
                  case "$keep" in
                    *" ''${link##*/} "*) ;;
                    *) rm -f -- "$link" ;;
                  esac
                done
                rmdir --ignore-fail-on-non-empty "$root"
              fi
            '';
          };
        }
      ];
    };
in
{
  flake.nixosModules.apps."ida-pro" = IdaProModule;
}
