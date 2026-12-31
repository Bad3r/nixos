/*
  Package: tcpdump
  Description: Network sniffer.
  Homepage: https://www.tcpdump.org/
  Documentation: https://www.tcpdump.org/
  Repository: https://github.com/the-tcpdump-group/tcpdump

  Summary:
    * Captures and decodes packets from live interfaces or saved capture files.
    * Supports Berkeley Packet Filter expressions, capture rotation, and raw pcap output.

  Options:
    -i interface: Capture packets on a specific network interface.
    -c count: Stop after processing a fixed number of packets.
    -r file: Read packets from an existing capture file instead of a live interface.
    -w file: Write raw packets to a capture file for later analysis.
    -s snaplen: Limit how many bytes of each packet are captured.

  Notes:
    * `wheel` users capture without `sudo`.
    * `-z` is refused for non-root callers.
*/
_:
let
  TcpdumpModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.tcpdump.extended;

      # security.wrappers raises cap_net_raw and cap_net_admin into the ambient
      # set (wrapper.c:137), which survives execve into a file without
      # capabilities, so a non-root -z child at tcpdump.c:3173 would inherit
      # both. Root already has the administrative context that this wrapper
      # grants, so it keeps the normal -z workflow. The filter has to be a
      # compiled binary: cap wrappers are not setuid, so euid == uid, bash
      # never enters privileged mode, and BASH_ENV is absent from glibc's
      # unsecvars.h.
      argvFilter = pkgs.writeCBin "tcpdump-argv-filter" (
        ''
          #define PROGRAM "${lib.getExe' cfg.package "tcpdump"}"

        ''
        + builtins.readFile ./_tcpdump-argv-filter.c
      );
    in
    {
      options.programs.tcpdump.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable tcpdump.";
        };

        package = lib.mkPackageOption pkgs "tcpdump" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];

        security.wrappers.tcpdump = {
          source = "${argvFilter}/bin/tcpdump-argv-filter";
          capabilities = "cap_net_raw,cap_net_admin+ep";
          owner = "root";
          group = "wheel";
          permissions = "u+rx,g+x";
        };
      };
    };
in
{
  flake.nixosModules.apps.tcpdump = TcpdumpModule;
}
