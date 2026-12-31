{
  config,
  inputs,
  lib,
  ...
}:
{
  perSystem =
    { pkgs, ... }:
    let
      homeDirectory = "/tmp/zsh-check";
      netrcFile = "${homeDirectory}/run/nix-netrc";

      hm = inputs.home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        extraSpecialArgs = {
          inherit inputs;
          # The gates that carry zsh code. Alias groups only add strings, so their gates stay off.
          osConfig = {
            nix.settings.netrc-file = netrcFile;
            programs = {
              libnotify.extended.enable = true;
              forgit.extended = {
                enable = true;
                package = pkgs.zsh-forgit;
              };
              lazygit.extended = {
                enable = true;
                package = pkgs.lazygit;
              };
              kitty.extended.enable = true;
            };
          };
        };
        modules = [
          config.flake.homeManagerModules.zsh
          # Its `lg` wrapper is an autoloaded function of its own.
          config.flake.homeManagerModules.apps.lazygit
          # Same for its `kssh` wrapper.
          config.flake.homeManagerModules.apps.kitty
          {
            home = {
              inherit homeDirectory;
              username = "zsh-check";
              stateVersion = (lib.importJSON "${inputs.home-manager}/release.json").release;
              enableNixpkgsReleaseCheck = false;
            };
          }
        ];
      };

      siteFunctionNames = lib.attrNames hm.config.programs.zsh.siteFunctions;
    in
    {
      # `zsh -n` catches syntax errors; the interactive start catches what only fails at run
      # time: a missing plugin file, a compdef before compinit, an option zsh rejects.
      checks."shell/zsh-startup" =
        pkgs.runCommand "zsh-startup-check"
          {
            # Opts this check into the build step in .github/workflows/check.yml.
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.zsh
              pkgs.libnotify
              pkgs.util-linux
            ];
          }
          (
            ''
              home_dir=${homeDirectory}
              files=${hm.config.home-files}
              profile=${hm.config.home.path}
              site_functions=(${lib.escapeShellArgs siteFunctionNames})
              netrc_file=${netrcFile}
              url_functions=${../../../tests/zsh-startup/url-functions.zsh}

            ''
            + builtins.readFile ../../../tests/zsh-startup/run.sh
          );
    };
}
