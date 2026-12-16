/*
  Links every program Home Manager installs for the owner into the system
  profile, so processes that reset PATH to the system directories (desktop
  apps, sandboxes, xdg-open fallbacks) still find them. On a name clash the
  system package wins.
*/
{ metaOwner, ... }:
{
  flake.nixosModules.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      ownerName = metaOwner.username;
      homePath = config.home-manager.users.${ownerName}.home.path;
    in
    {
      environment.systemPackages = [
        (lib.lowPrio (
          pkgs.runCommandLocal "home-manager-bin-${ownerName}" { } ''
            mkdir -p $out
            ln -s ${homePath}/bin $out/bin
          ''
        ))
      ];
    };
}
