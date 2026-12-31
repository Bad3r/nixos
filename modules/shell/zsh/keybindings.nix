{
  flake.homeManagerModules.zsh =
    { lib, ... }:
    {
      # 1050: after the tool integrations (fzf 910, atuin 1000) so these win, before syntax highlighting (1200).
      programs.zsh.initContent = lib.mkOrder 1050 (builtins.readFile ./_keybindings.zsh);
    };
}
