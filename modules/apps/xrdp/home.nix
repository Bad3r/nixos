/*
  Package: xrdp
  Description: Open-source Remote Desktop Protocol (RDP) server, bridged here to the live X11 console over Cloudflare Mesh.
  Homepage: https://www.xrdp.org/
  Documentation: https://github.com/neutrinolabs/xrdp/wiki
  Repository: https://github.com/neutrinolabs/xrdp

  Summary:
    * Runs `xrdp-chansrv` in the live X11 user session for clipboard, FUSE drive redirection, and audio channels.
    * Loads `pipewire-module-xrdp` as a low-priority PipeWire sink and source so RDP audio stays available without displacing local output.
*/
_: {
  flake.homeManagerModules.apps.xrdp =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      xrdpActive =
        lib.attrByPath [ "services" "xrdp" "extended" "enable" ] false osConfig
        && lib.attrByPath [ "programs" "cloudflare-warp" "extended" "enrolled" ] false osConfig;
      xrdpPackage = lib.attrByPath [ "services" "xrdp" "extended" "package" ] pkgs.xrdp osConfig;
      audioActive =
        xrdpActive
        && lib.attrByPath [ "services" "xrdp" "extended" "audio" "enable" ] false osConfig
        && lib.attrByPath [ "services" "pipewire" "enable" ] false osConfig;
      ownerUid = lib.attrByPath [ "users" "users" config.home.username "uid" ] 1000 osConfig;
      socketDir = "/run/xrdp/${toString ownerUid}";
      sessionTarget =
        if config.xsession.windowManager.i3.enable then "i3-session.target" else "graphical-session.target";
      pipewireModuleXrdp = pkgs.callPackage ./_pipewire-module-xrdp.nix { };
      pwAudioRunner = pkgs.writeShellApplication {
        name = "xrdp-pipewire-audio";
        runtimeInputs = [ pkgs.pipewire ];
        text = ''
          exec pw-cli -m -d load-module libpipewire-module-xrdp \
            sink.node.latency=2048 \
            'sink.stream.props={node.name=xrdp-sink node.description="RDP Audio" priority.session=10}' \
            'source.stream.props={node.name=xrdp-source node.description="RDP Microphone" priority.session=10}'
        '';
      };
    in
    {
      config = lib.mkIf xrdpActive {
        systemd.user.services = {
          xrdp-chansrv = {
            Unit = {
              Description = "xrdp virtual channels server";
              PartOf = [ "graphical-session.target" ];
              After = [ sessionTarget ];
            };
            Install.WantedBy = [ sessionTarget ];
            Service = {
              Environment = [
                "XRDP_SOCKET_PATH=${socketDir}"
                "PATH=/run/wrappers/bin:${pkgs.fuse3}/bin:${pkgs.coreutils}/bin"
              ];
              ExecStart = "${xrdpPackage}/bin/xrdp-chansrv";
              Restart = "on-failure";
              RestartSec = 2;
            };
          };

          xrdp-pipewire-audio = lib.mkIf audioActive {
            Unit = {
              Description = "PipeWire xrdp audio redirection module";
              PartOf = [ "graphical-session.target" ];
              BindsTo = [ "pipewire.service" ];
              After = [
                "pipewire.service"
                "xrdp-chansrv.service"
              ];
            };
            Install.WantedBy = [ sessionTarget ];
            Service = {
              Environment = [
                "XRDP_SOCKET_PATH=${socketDir}"
                "XRDP_PULSE_SINK_SOCKET=xrdp_chansrv_audio_out_socket_0"
                "XRDP_PULSE_SOURCE_SOCKET=xrdp_chansrv_audio_in_socket_0"
                "PIPEWIRE_MODULE_DIR=${pipewireModuleXrdp}/lib/pipewire-0.3:${pkgs.pipewire}/lib/pipewire-0.3"
              ];
              ExecStart = lib.getExe pwAudioRunner;
              Restart = "on-failure";
              RestartSec = 3;
            };
          };
        };
      };
    };
}
