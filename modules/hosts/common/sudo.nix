{
  metaOwner,
  ...
}:
let
  body = {
    security.sudo-rs = {
      enable = true;
      wheelNeedsPassword = true;
      extraConfig = ''
        Defaults passwd_timeout=0
        Defaults timestamp_timeout=10
        Defaults pwfeedback
        Defaults env_keep += "SSH_AUTH_SOCK"
      '';
      extraRules = [
        {
          # sudo-rs compares the path that the shell finds; it does not follow
          # the link in the system profile to the store.
          commands = [
            {
              command = "/run/current-system/sw/bin/systemctl suspend";
              options = [ "NOPASSWD" ];
            }
            {
              command = "/run/current-system/sw/bin/reboot";
              options = [ "NOPASSWD" ];
            }
            {
              command = "/run/current-system/sw/bin/poweroff";
              options = [ "NOPASSWD" ];
            }
          ];
          groups = [ "wheel" ];
        }
      ];
    };

    users.users.${metaOwner.username}.extraGroups = [ "wheel" ];
  };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
