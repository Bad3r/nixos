_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.camoucat = pkgs.callPackage ../../../packages/camoucat { };
    };
}
