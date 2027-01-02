# The refusal branches in hook-gitleaks are reachable from no other check:
# pre-commit.check.enable = false keeps the hook out of `checks`, and
# check.yml's format-and-gitleaks exercises only a full clone with secrets/
# absent and no ignore file, read whole or through --range. Since that job made this hook the only
# credential gate on the merge path, a branch that stops refusing produces a
# green check rather than an eval error, which is the failure every guard here
# was added to prevent.
#
# Unlike gitleaks-allowlist-scope this cannot throw at eval: the branches are
# shell, so proving them needs the built hook run against real repositories.
# check-compliance forces drvPaths and never builds check outputs, so this
# derivation is built explicitly by the format-and-gitleaks job. Adding it to `checks`
# alone would assert nothing.
{ rootPath, ... }:
{
  perSystem =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      configs = lib.fileset.toSource {
        root = rootPath + "/.gitleaks";
        fileset = lib.fileset.fileFilter (file: file.hasExt "toml") (rootPath + "/.gitleaks");
      };
    in
    {
      checks.hook-gitleaks-guards = pkgs.runCommandLocal "hook-gitleaks-guards" {
        inherit configs;
        nativeBuildInputs = [
          pkgs.git
          pkgs.jq
          # Recording a baseline fixture needs gitleaks directly; the hook's
          # writeShellApplication wrapper puts it on its own PATH, not the
          # builder's.
          pkgs.gitleaks
          config.packages.hook-gitleaks
        ];
      } (builtins.readFile ../../../tests/gitleaks-guards/run.sh);
    };
}
