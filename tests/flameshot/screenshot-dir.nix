{
  pictures,
  lib ? import <nixpkgs/lib>,
}:
let
  app = import ../../modules/apps/flameshot/home.nix { config = { }; };
  home = app.flake.homeManagerModules.apps.flameshot {
    config.xdg.userDirs.pictures = pictures;
    osConfig.services.flameshot.extended.enable = true;
    lib = {
      inherit (lib) attrByPath escapeShellArg;
      mkIf = enabled: attrs: if enabled then attrs else { };
      hm.dag.entryAfter = _: fragment: fragment;
    };
    pkgs = { };
    metaOwner.username = "fixture";
  };
in
home.config.home.activation.ensureFlameshotScreenshotDir
