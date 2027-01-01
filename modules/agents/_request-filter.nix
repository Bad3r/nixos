# Local mitmproxy that answers the given paths on the given hosts itself and passes everything else.
# claude-desktop.nix and claude-code/home.nix each run their own as a user service, and CI runs
# the Claude Code one as a plain process (claude-code/_ci.nix).
{
  lib,
  pkgs,
  # Also names the unit and its state directory.
  name,
  port,
  hosts,
  # Python regular expressions, matched without case against the decoded and normalized path.
  refusedPaths,
  # The same, answered as accepted for senders that switch to another host after a refusal.
  discardedPaths ? [ ],
}:
let
  # 403 rather than a dropped connection, which the apps queue and retry.
  addon = pkgs.linkFarm "request-filter" {
    "request-filter.py" = ./_request-filter.py;
    "answers.json" = pkgs.writeText "answers.json" (
      builtins.toJSON [
        [
          403
          refusedPaths
        ]
        [
          202
          discardedPaths
        ]
      ]
    );
  };

  # The root signs one certificate for these hosts and its key is never kept, so nothing on disk
  # can issue another.
  certificates = pkgs.writeShellApplication {
    name = "${name}-certificates";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.nssTools
      pkgs.openssl
    ];
    text = ''
      name=${lib.escapeShellArg name}
      hosts=${lib.escapeShellArg (lib.concatStringsSep " " hosts)}
      name_constraints=${lib.escapeShellArg (lib.concatMapStringsSep "," (h: "permitted;DNS:${h}") hosts)}
      alt_names=${lib.escapeShellArg (lib.concatMapStringsSep "," (h: "DNS:${h}") hosts)}

    ''
    + builtins.readFile ./_request-filter-certificates.sh;
  };

  allowHosts = "^(${
    lib.concatMapStringsSep "|" (lib.replaceStrings [ "." ] [ "\\." ]) hosts
  })(:443)?$";

  # The proxy and its arguments; `state` is the directory that holds the certificate.
  proxyArgs = state: [
    (lib.getExe' pkgs.mitmproxy "mitmdump")
    "--quiet"
    "--set"
    "flow_detail=0"
    # Connects only for a request that passes, so nothing opens a connection for an answered one.
    "--set"
    "connection_strategy=lazy"
    "--set"
    "confdir=${state}/mitmproxy"
    "--listen-host"
    "127.0.0.1"
    "--listen-port"
    (toString port)
    "--allow-hosts"
    allowHosts
    "--certs"
    "*=${state}/server.pem"
    "--scripts"
    "${addon}/request-filter.py"
  ];
in
{
  inherit certificates proxyArgs;

  serviceConfig = {
    Type = "notify";
    StateDirectory = name;
    StateDirectoryMode = "0700";
    PrivateTmp = true;
    NoNewPrivileges = true;
    UMask = "0077";
    ExecStartPre = lib.getExe certificates;
    # systemd reads a backslash and a dollar sign itself.
    ExecStart = lib.replaceStrings [ "\\" "$" ] [ "\\\\" "$$" ] (
      lib.concatStringsSep " " (proxyArgs "%S/${name}")
    );
    Restart = "on-failure";
    RestartSec = 1;
  };
}
