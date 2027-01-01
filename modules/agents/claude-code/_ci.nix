# Claude Code for the GitHub jobs (.github/actions/claude-code): the privacy variables of
# _env.nix and the filter of _filter-rules.nix, without the rest of songbird's setup.
{
  lib,
  pkgs,
  claude-code,
  # Not songbird's port, whose own filter would hold it when `act` runs a job there.
  port ? 18096,
}:
let
  name = "claude-code-filter";
  env = import ./_env.nix;
  rules = import ./_filter-rules.nix;
  filter = import ../_request-filter.nix {
    inherit
      lib
      pkgs
      name
      port
      ;
    hosts = rules.hosts ++ rules.reportHosts;
    inherit (rules) refusedPaths discardedPaths;
  };
  proxy = "http://127.0.0.1:${toString port}";

  # The filter keeps running after the command that starts it, until the job ends.
  startFilter = pkgs.writeShellApplication {
    inherit name;
    runtimeInputs = [
      pkgs.coreutils
      pkgs.util-linux
    ];
    text = ''
      certificates=${lib.getExe filter.certificates}
      port=${toString port}
      export STATE_DIRECTORY="$RUNNER_TEMP/${name}"
      proxy=(${lib.escapeShellArgs (filter.proxyArgs "@state@")})
      proxy=("''${proxy[@]//@state@/"$STATE_DIRECTORY"}")

    ''
    + builtins.readFile ./_ci-filter.sh;
  };

  # Set here and not for the job, so the action's own requests stay as they are. Programs that
  # Claude Code starts inherit the proxy, which passes every host outside `hosts` on unopened.
  claude = pkgs.writeShellScriptBin "claude" ''
    ${lib.concatMapStringsSep "\n" (
      var: "export ${var}=${lib.escapeShellArg env.vars.${var}}"
    ) env.privacy}
    export HTTPS_PROXY=${proxy} https_proxy=${proxy}
    export NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1
    export NODE_EXTRA_CA_CERTS="$RUNNER_TEMP/${name}/root.pem"
    exec ${lib.getExe' claude-code "claude"} "$@"
  '';
in
pkgs.symlinkJoin {
  name = "claude-code-ci";
  paths = [
    claude
    startFilter
  ];
}
