# Claude Code for the GitHub jobs. Evaluates two flake.lock inputs and not the flake, so a pull
# request that breaks the flake still gets its review.
let
  lock = builtins.fromJSON (builtins.readFile ../../../flake.lock);
  input =
    name:
    builtins.getFlake (builtins.flakeRefToString lock.nodes.${lock.nodes.root.inputs.${name}}.locked);
  system = "x86_64-linux";
  pkgs = (input "nixpkgs").legacyPackages.${system};
in
import ../../../modules/agents/claude-code/_ci.nix {
  inherit (pkgs) lib;
  inherit pkgs;
  claude-code = import ../../../modules/agents/claude-code/_patched.nix {
    inherit pkgs;
    inherit ((input "llm-agents").packages.${system}) claude-code;
  };
}
