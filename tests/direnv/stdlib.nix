let
  module = (import ../../modules/apps/direnv/home.nix { }).flake.homeManagerModules.apps.direnv;
  evaluated = module {
    lib.mkIf = _: value: value;
    osConfig = { };
    pkgs = { };
  };
in
evaluated.config.programs.direnv.stdlib
