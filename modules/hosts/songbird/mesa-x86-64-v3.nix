/*
  Mesa built for x86-64-v3 on songbird.

  Only the 64-bit driver set changes. Drivers load from /run/opengl-driver,
  so packages that link Mesa keep the cached generic build.
*/
_: {
  configurations.nixos.songbird.module =
    { pkgs, ... }:
    {
      hardware.graphics.package = pkgs.mesa.override {
        stdenv = pkgs.stdenvAdapters.withCFlags [ "-march=x86-64-v3" ] pkgs.stdenv;
      };
    };
}
