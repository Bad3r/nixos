# songbird's own Claude Code launcher and request filter unit.
let
  flake = builtins.getFlake "path:${toString ../../..}";
  home = flake.nixosConfigurations.songbird.config.home-manager.users.vx;
  pkgs = flake.inputs.nixpkgs.legacyPackages.x86_64-linux;
in
pkgs.linkFarm "claude-code-songbird" {
  claude = home.home.file.".local/bin/claude".source;
  "claude-code-filter.service" = home.xdg.configFile."systemd/user/claude-code-filter.service".source;
  "bin/rg" = pkgs.lib.getExe pkgs.ripgrep;
}
