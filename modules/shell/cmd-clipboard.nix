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
  ccpInit = ''
    # ccp <command> [args...] - run a command, show its output on the
    # terminal, and copy "$ command\n<output>\n" to the X11 clipboard.
    ccp() {
      if ! command -v xsel >/dev/null 2>&1; then
        printf 'ccp: xsel not found in PATH\n' >&2
        return 127
      fi
      if [ "$#" -eq 0 ]; then
        printf 'usage: ccp <command> [args...]\n' >&2
        return 2
      fi
      local _ccp_quoted="" _ccp_arg
      for _ccp_arg in "$@"; do
        if [ -z "$_ccp_quoted" ]; then
          _ccp_quoted=$(printf '%q' "$_ccp_arg")
        else
          _ccp_quoted="$_ccp_quoted $(printf '%q' "$_ccp_arg")"
        fi
      done
      # The subshell keeps the traps and pipefail setting local to ccp.
      (
        _ccp_out=$(mktemp -t ccp.XXXXXX) || exit 1
        trap 'command rm -f -- "$_ccp_out"' EXIT
        trap 'exit 130' INT TERM
        _ccp_had_pipefail=false
        if [[ -o pipefail ]]; then _ccp_had_pipefail=true; fi
        set -o pipefail
        {
          if [ "$_ccp_had_pipefail" = false ]; then set +o pipefail; fi
          printf '$ %s\n' "$_ccp_quoted"
          "$@"
        } 2>&1 | {
          # A reader such as head can close the pipe early, which ends tee with 141.
          tee "$_ccp_out" || [ "$?" -eq 141 ] || { printf 'ccp: capture failed\n' >&2; exit 1; }
          xsel -ib <"$_ccp_out" >/dev/null || { printf 'ccp: clipboard write failed\n' >&2; exit 1; }
        }
      )
    }
  '';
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
          ''
            set -euo pipefail
            shopt -s nullglob

            mkdir -p bin tmp
            cat >bin/xsel <<'EOF'
            #!${pkgs.bash}/bin/bash
            set -euo pipefail
            if [ "''${XSEL_FAIL:-0}" = 1 ]; then
              exit 1
            fi
            cat >"$CLIPBOARD_FILE"
            EOF
            chmod +x bin/xsel

            cat >bin/emit-and-fail <<'EOF'
            #!${pkgs.bash}/bin/bash
            printf 'stdout-line\n'
            printf 'stderr-line\n' >&2
            exit 42
            EOF
            chmod +x bin/emit-and-fail

            export PATH="$PWD/bin:$PATH"
            export TMPDIR="$PWD/tmp"

            for shell_bin in bash zsh; do
              export CLIPBOARD_FILE="$PWD/clip-$shell_bin.txt"
              extra_init=""
              if [ "$shell_bin" = zsh ]; then
                extra_init="setopt NO_CLOBBER"
              fi
              "$shell_bin" <<EOF
            set -u
            $extra_init
            # Zsh puts aliases into the text of a trap.
            alias rm=false
            source ${ccpScript}

            ccp printf 'ok\n' >out-$shell_bin.txt
            rc=\$?
            [ "\$rc" -eq 0 ] || { echo "$shell_bin: expected 0, got \$rc" >&2; exit 1; }
            grep -qxF 'ok' "$CLIPBOARD_FILE" || { echo "$shell_bin: missing ok in clipboard" >&2; exit 1; }
            grep -qF '$ printf ok' "$CLIPBOARD_FILE" || { echo "$shell_bin: missing command line in clipboard" >&2; exit 1; }

            ccp emit-and-fail >fail-$shell_bin.txt
            rc=\$?
            [ "\$rc" -eq 42 ] || { echo "$shell_bin: expected 42, got \$rc" >&2; exit 1; }
            grep -qxF 'stdout-line' "$CLIPBOARD_FILE" || { echo "$shell_bin: missing stdout in clipboard" >&2; exit 1; }
            grep -qxF 'stderr-line' "$CLIPBOARD_FILE" || { echo "$shell_bin: missing stderr in clipboard" >&2; exit 1; }

            ccp seq 200000 | head -n 1 >/dev/null
            grep -qxF '$ seq 200000' "$CLIPBOARD_FILE" || { echo "$shell_bin: a closed reader left the clipboard as it was" >&2; exit 1; }

            XSEL_FAIL=1 ccp true 2>xsel-$shell_bin.err
            rc=\$?
            [ "\$rc" -eq 1 ] || { echo "$shell_bin: expected 1 on xsel failure, got \$rc" >&2; exit 1; }
            rc=0
            ccp exit 42 || rc=\$?
            [ "\$rc" -eq 42 ] || exit 1
            wrapped_pipeline() { false | true; }
            ccp wrapped_pipeline || exit 1
            set -o pipefail
            rc=0
            ccp exec emit-and-fail || rc=\$?
            [ "\$rc" -eq 42 ] || exit 1
            rc=0
            XSEL_FAIL=1 ccp exit 42 || rc=\$?
            [ "\$rc" -eq 1 ] || exit 1
            EOF
              leftovers=("$TMPDIR"/ccp.*)
              [ "''${#leftovers[@]}" -eq 0 ] || {
                echo "$shell_bin: leaked temp files: ''${leftovers[*]}" >&2
                exit 1
              }
            done

            touch "$out"
          '';
    };
}
