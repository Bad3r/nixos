/*
  Package: radicle-node
  Description: Radicle node and `rad` CLI for peer-to-peer code collaboration on Git.
  Homepage: https://radicle.dev/
*/

_: {
  flake.homeManagerModules.apps."radicle-node" =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      nixosCfg = lib.attrByPath [ "programs" "radicle-node" "extended" ] { } osConfig;
      notRunning = pkgs.writeShellScript "radicle-node-not-running" ''
        if ${lib.getExe' nixosCfg.package "rad"} node status --only nid; then
          echo "a node started outside this unit is already running" >&2
          exit 1
        fi
      '';
    in
    {
      config = lib.mkIf (nixosCfg.enable or false) {
        # `rad auth` writes ~/.radicle/config.json and fails on the read-only store link this module would put there.
        programs.radicle.enable = false;

        # Starts once `rad auth` has created the identity key. For an encrypted key, store the passphrase once;
        # `-n` keeps a trailing newline out of it:
        # mkdir -p ~/.config/credstore.encrypted
        # systemd-ask-password -n | systemd-creds encrypt --user --name=dev.radicle.node.passphrase - ~/.config/credstore.encrypted/dev.radicle.node.passphrase
        services.radicle.node = {
          enable = true;
          inherit (nixosCfg) package;
          # A crash leaves the control socket behind, and the node refuses to start while the file exists.
          args = "--force";
        };
        systemd.user.services.radicle-node.Service = {
          # --force would also take the socket from a node started by hand.
          ExecStartPre = "${notRunning}";
          ImportCredential = [ "dev.radicle.node.passphrase" ];
        };

        # Nothing but login starts the service; retry when the key or the passphrase lands.
        systemd.user.paths.radicle-node = {
          Unit.Description = "Start Radicle Node when its key or passphrase appears";
          Path.PathChanged = [
            "${config.home.homeDirectory}/.radicle/keys"
            "${config.xdg.configHome}/credstore.encrypted"
          ];
          Install.WantedBy = [ "paths.target" ];
        };
      };
    };
}
