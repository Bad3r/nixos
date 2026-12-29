_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.scip-python = pkgs.callPackage ../../../packages/scip-python { };
    };
}
