{ lib, ... }:
let
  # Clients forward the user nix.conf to the daemon, which drops restricted
  # settings from every user but root with a warning.
  clientSettings = {
    # CppNix (nix_bindings_expr) rejects "ask" because accept-flake-config is Boolean there.
    accept-flake-config = true;
    # Disabled due to upstream nixpkgs warning in make-options-doc
    # See: https://github.com/NixOS/nixpkgs/issues/485682
    abort-on-warn = false;
    # IFD consumers in this repo:
    #   * nix-doom-emacs-unstraightened: evaluates a JSON manifest produced
    #     by a build derivation.
    allow-import-from-derivation = true;
    cores = lib.mkDefault 0;
    experimental-features = [
      "nix-command"
      "flakes"
      # `pipe-operator` gates `|>`; `flake-self-attrs` gates
      # `self.submodules = true` in flake.nix.
      "pipe-operator"
      "flake-self-attrs"
    ];
  };
  settings = clientSettings // {
    # Links each path before it is valid, so files of running processes are never swapped.
    auto-optimise-store = true;
    keep-outputs = false;
  };
in
{
  options.nix.settings = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.anything;
  };
  config = {
    nix.settings = settings;
    flake.nixosModules.base.nix.settings = settings;

    flake.homeManagerModules.base = _: {
      nix.settings = clientSettings;
    };
  };
}
