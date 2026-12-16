/*
  Package: tuicr
  Description: Code review TUI with vim keybindings for local diffs and forge pull requests.
  Homepage: https://tuicr.dev
  Documentation: https://github.com/agavra/tuicr/blob/main/docs/CONFIG.md
  Repository: https://github.com/agavra/tuicr

  Summary:
    * Reviews working-tree changes, commit ranges, and pull requests in the terminal.
    * Exports review comments to the clipboard or submits them to a forge.

  Options:
    -r, --revisions <REVSET>: Review a commit range or revset.
    -w, --working-tree: Include uncommitted changes.
    -A, --all-files: Review every tracked file in the current repository.
    --theme <THEME>: Select a bundled or local color theme.
    --stdout: Export to standard output instead of the clipboard.
    pr <ref>: Review a pull request, merge request, or Gerrit change.
*/
_:
let
  TuicrModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.tuicr.extended;
    in
    {
      options.programs.tuicr.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable tuicr.";
        };

        package = lib.mkPackageOption pkgs "tuicr" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.tuicr = TuicrModule;
}
