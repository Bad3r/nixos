/*
  Shell function: ccp (Command Copy)

  Description:
    Runs a command and copies both the command line and its captured
    output to the X11 clipboard via xsel, while also displaying the
    output on the terminal. Works in interactive bash and zsh sessions.

  Usage:
    ccp <command> [args...]

  Example:
    $ ccp hostname
    $ hostname
    songbird
    # Clipboard contains:
    #   $ hostname
    #   songbird

  Notes:
    * Wired through `environment.interactiveShellInit`, which NixOS folds
      into both `programs.bash.interactiveShellInit` and
      `programs.zsh.interactiveShellInit`. The function syntax used is
      compatible with both shells (POSIX function, `local`, `printf %q`).
    * Captures stderr alongside stdout (`2>&1`) so error messages also
      land in the clipboard.
    * Aliases at the call site are NOT expanded (e.g. `ccp ls` runs the
      `ls` binary, not an `ls=eza` alias). Pass the underlying command.
    * Returns the wrapped command's exit status, or 1 when xsel cannot write
      the clipboard (for example with no display reachable) or capture fails,
      after the output has reached the terminal.
    * Requires `xsel`, which apps-enable.nix enables.
*/
let
  ccpInit = builtins.readFile ./_cmd-clipboard.sh;
in
{
  flake.nixosModules.base = {
    environment.interactiveShellInit = ccpInit;
  };

  perSystem =
    { pkgs, ... }:
    let
      ccpScript = pkgs.writeText "ccp-init.sh" ccpInit;
    in
    {
      checks."shell/cmd-clipboard" =
        pkgs.runCommand "cmd-clipboard-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.bash
              pkgs.zsh
              pkgs.coreutils
              pkgs.gnugrep
            ];
          }
          (
            ''
              ccp_script=${ccpScript}
              ccp_test=${../../tests/cmd-clipboard/ccp.sh}

            ''
            + builtins.readFile ../../tests/cmd-clipboard/run.sh
          );
    };
}
