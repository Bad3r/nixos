{
  lib,
  writeShellApplication,
  coreutils,
  curl,
  gnused,
  jq,
  systemd,
}:

writeShellApplication {
  name = "dnsleak";

  runtimeInputs = [
    coreutils
    curl
    gnused
    jq
    systemd
  ];

  text = builtins.readFile ./dnsleak.sh;

  meta = {
    description = "Check whether DNS lookups leave through a resolver other than Cloudflare WARP's";
    homepage = "https://github.com/Bad3r/nixos";
    license = lib.licenses.mit;
    mainProgram = "dnsleak";
    platforms = lib.platforms.linux;
  };
}
