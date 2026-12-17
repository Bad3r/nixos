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
      ...
    }:
    let
      nixosCfg = lib.attrByPath [ "programs" "radicle-node" "extended" ] { } osConfig;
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
        };
        systemd.user.services.radicle-node.Service.ImportCredential = [ "dev.radicle.node.passphrase" ];

        # The service's key-file condition is checked only at login; retry the start when the key or the passphrase lands.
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
