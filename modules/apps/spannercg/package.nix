_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.spannercg = pkgs.callPackage ../../../packages/spannercg { };
    };
}
