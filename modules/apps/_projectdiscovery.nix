# ProjectDiscovery tools send a hashed machine ID with the update check they
# run on every start; Nix manages their updates.
{ lib, pkgs }:
package:
pkgs.symlinkJoin {
  inherit (package) name meta;
  paths = [ package ];
  nativeBuildInputs = [ pkgs.makeWrapper ];
  postBuild = ''
    wrapProgram "$out/bin/${package.meta.mainProgram}" --add-flags -disable-update-check
  '';
}
