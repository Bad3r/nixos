_: {
  perSystem =
    { pkgs, ... }:
    {
      packages.hook-zizmor = pkgs.writeShellApplication {
        name = "hook-zizmor";
        runtimeInputs = [
          pkgs.gh
          pkgs.zizmor
        ];
        # Without a token, zizmor drops the online audits and still passes.
        text = # bash
          ''
            unset ZIZMOR_OFFLINE ZIZMOR_NO_ONLINE_AUDITS
            token=''${GH_TOKEN:-''${GITHUB_TOKEN:-''${ZIZMOR_GITHUB_TOKEN:-}}}
            if [ -z "$token" ] && ! token=$(gh auth token --hostname github.com); then
              echo "hook-zizmor: no GitHub token; run 'gh auth login' or set GH_TOKEN" >&2
              exit 1
            fi
            GH_TOKEN=$token exec zizmor "$@"
          '';
      };
    };
}
