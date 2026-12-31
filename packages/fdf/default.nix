{
  lib,
  runtimeShell,
  writeShellApplication,
  ripgrep,
  fzf,
  bat,
  coreutils,
  gnused,
}:

writeShellApplication {
  name = "fdf";

  meta = {
    description = "Interactive ripgrep with fzf live search and preview";
    longDescription = ''
      Combines ripgrep and fzf for interactive fuzzy searching across files.

      Features:
      - Live search: re-runs ripgrep as you type
      - Syntax-highlighted preview with bat
      - Opens selected result in $EDITOR at the matching line
      - Respects .gitignore by default

      Usage:
        fdf [INITIAL_QUERY] [DIRECTORY]

      Keybindings:
        Enter     - Open selected file in $EDITOR at line
        Ctrl-/    - Toggle preview window
        Ctrl-u/f  - Scroll preview up/down
    '';
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
    mainProgram = "fdf";
  };

  runtimeInputs = [
    ripgrep
    fzf
    bat
    coreutils
    gnused
  ];

  text = "runtime_shell=${runtimeShell}\n\n" + builtins.readFile ./fdf.sh;
}
