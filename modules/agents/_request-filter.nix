# Local mitmproxy that answers the given paths on the given hosts itself and passes everything else.
# claude-desktop.nix and claude-code/home.nix each run their own.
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
  addon = pkgs.writeText "request-filter.py" ''
    import json
    import os
    import posixpath
    import re
    import socket
    from urllib.parse import unquote

    from mitmproxy import http

    ANSWERS = [
        (re.compile(pattern, re.IGNORECASE), status)
        for status, patterns in json.loads(
            r"""${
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
            }"""
        )
        for pattern in patterns
    ]


    def answer(flow: http.HTTPFlow) -> int | None:
        path = flow.request.path.split("?", 1)[0]
        while (decoded := unquote(path)) != path:
            path = decoded
        path = posixpath.normpath("/" + path.replace("\\", "/").lstrip("/"))
        return next((status for pattern, status in ANSWERS if pattern.search(path)), None)


    def running() -> None:
        # Called only once the port is bound, so `systemctl start` fails when another program holds it.
        address = os.environ["NOTIFY_SOCKET"]
        if address.startswith("@"):
            address = "\0" + address[1:]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notify:
            notify.sendto(b"READY=1", address)


    def requestheaders(flow: http.HTTPFlow) -> None:
        if answer(flow) is None:
            flow.request.stream = True


    def request(flow: http.HTTPFlow) -> None:
        status = answer(flow)
        if status is not None:
            flow.response = http.Response.make(status, b"{}", {"content-type": "application/json"})


    def responseheaders(flow: http.HTTPFlow) -> None:
        flow.response.stream = True
  '';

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
      umask 077
      cd "$STATE_DIRECTORY"
      hosts=${lib.escapeShellArg (lib.concatStringsSep " " hosts)}
      if [ -d nssdb ] && [ -e root.pem ] && [ -e hosts ] && [ "$(cat hosts)" = "$hosts" ] &&
        openssl x509 -checkend 2592000 -noout -in server.pem >/dev/null 2>&1; then
        exit 0
      fi

      # A private temp dir of the unit, removed when the unit stops.
      work="$(mktemp -d)"
      openssl ecparam -name prime256v1 -genkey -noout -out "$work/root.key"
      openssl req -x509 -new -key "$work/root.key" -out "$work/root.pem" -days 397 \
        -subj "/CN=${name} local filter" \
        -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
        -addext "keyUsage=critical,keyCertSign" \
        -addext "nameConstraints=critical,${lib.concatMapStringsSep "," (h: "permitted;DNS:${h}") hosts}"
      openssl ecparam -name prime256v1 -genkey -noout -out "$work/leaf.key"
      openssl req -new -key "$work/leaf.key" -subj "/CN=${lib.head hosts}" -out "$work/leaf.csr"
      printf '%s\n' "subjectAltName=${lib.concatMapStringsSep "," (h: "DNS:${h}") hosts}" \
        "extendedKeyUsage=serverAuth" "basicConstraints=critical,CA:FALSE" >"$work/leaf.ext"
      openssl x509 -req -in "$work/leaf.csr" -CA "$work/root.pem" -CAkey "$work/root.key" \
        -days 397 -extfile "$work/leaf.ext" -out "$work/leaf.pem"
      shred -u "$work/root.key"

      mkdir -p nssdb
      [ -e nssdb/cert9.db ] || certutil -N -d sql:nssdb --empty-password
      while certutil -D -d sql:nssdb -n ${name} 2>/dev/null; do :; done
      certutil -A -d sql:nssdb -n ${name} -t C,, -i "$work/root.pem"
      cat "$work/root.pem" >root.pem
      cat "$work/leaf.key" "$work/leaf.pem" "$work/root.pem" >server.pem.new
      mv server.pem.new server.pem
      printf '%s\n' "$hosts" >hosts
    '';
  };

  allowHosts = "^(${
    lib.concatMapStringsSep "|" (lib.replaceStrings [ "." ] [ "\\\\." ]) hosts
  })(:443)?$$";
in
{
  serviceConfig = {
    Type = "notify";
    StateDirectory = name;
    StateDirectoryMode = "0700";
    PrivateTmp = true;
    NoNewPrivileges = true;
    UMask = "0077";
    ExecStartPre = lib.getExe certificates;
    ExecStart = lib.concatStringsSep " " [
      (lib.getExe' pkgs.mitmproxy "mitmdump")
      "--quiet"
      "--set flow_detail=0"
      "--set confdir=%S/${name}/mitmproxy"
      "--listen-host 127.0.0.1"
      "--listen-port ${toString port}"
      "--allow-hosts ${allowHosts}"
      "--certs *=%S/${name}/server.pem"
      "--scripts ${addon}"
    ];
    Restart = "on-failure";
    RestartSec = 1;
  };
}
