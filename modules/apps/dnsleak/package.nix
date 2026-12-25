_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.dnsleak = pkgs.callPackage ../../../packages/dnsleak { };
    };
}
