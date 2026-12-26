_:
let
  body = {
    # sudo-rs rejects -p next to --help and --version.
    environment.interactiveShellInit = ''
      su() {
        case "''${1-}" in
          -h | --help | -V | --version) command su "$@" ;;
          *) command su -p "$@" ;;
        esac
      }
    '';

    security.pam.services = {
      su = {
        setEnvironment = true;
        sshAgentAuth = true;
      };
      su-l = {
        setEnvironment = true;
        sshAgentAuth = true;
      };
    };
  };
in
{
  flake.nixosModules.hosts-common.imports = [ body ];
}
