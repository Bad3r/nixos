/*
  Package: radicle-node
  Description: Radicle node and `rad` CLI for peer-to-peer code collaboration on Git.
  Homepage: https://radicle.dev/
*/

_: {
  flake.homeManagerModules.apps."radicle-node" =
    { osConfig, lib, ... }:
    let
      nixosCfg = lib.attrByPath [ "programs" "radicle-node" "extended" ] { } osConfig;
    in
    {
      config = lib.mkIf (nixosCfg.enable or false) {
        # `rad auth` writes ~/.radicle/config.json and fails on the read-only store link this module would put there.
        programs.radicle.enable = false;

        # Starts once `rad auth` has created the identity key. For an encrypted key, store the passphrase once:
        # systemd-creds encrypt --user --name=dev.radicle.node.passphrase - ~/.config/credstore.encrypted/dev.radicle.node.passphrase
        services.radicle.node = {
          enable = true;
          inherit (nixosCfg) package;
        };
        systemd.user.services.radicle-node.Service.ImportCredential = [ "dev.radicle.node.passphrase" ];
      };
    };
}
