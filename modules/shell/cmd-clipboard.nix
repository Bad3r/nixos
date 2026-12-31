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
          ''
            ccp_script=${ccpScript}

            set -euo pipefail
            shopt -s nullglob

            mkdir -p bin tmp
            cat >bin/xsel <<'EOF'
            #!/usr/bin/env bash
            set -euo pipefail
            if [ "''${XSEL_FAIL:-0}" = 1 ]; then
              exit 1
            fi
            cat >"$CLIPBOARD_FILE"
            # The real xsel also stays in the background, without its first three files.
            sleep 30 </dev/null >/dev/null 2>&1 &
            EOF
            chmod +x bin/xsel

            cat >bin/emit-and-fail <<'EOF'
            #!/usr/bin/env bash
            printf 'stdout-line\n'
            printf 'stderr-line\n' >&2
            exit 42
            EOF
            chmod +x bin/emit-and-fail

            cat >bin/emit-and-wait <<'EOF'
            #!/usr/bin/env bash
            printf 'before the interrupt\n'
            exec sleep 30
            EOF
            chmod +x bin/emit-and-wait

            cat >bin/emit-on-interrupt <<'EOF'
            #!/usr/bin/env bash
            trap 'echo after the interrupt; exit 130' INT
            printf 'before the interrupt\n'
            while :; do sleep 0.1; done
            EOF
            chmod +x bin/emit-on-interrupt

            # The background process keeps the pipe open and ignores Ctrl+C,
            # so that it takes another one.
            cat >bin/emit-and-leave <<'EOF'
            #!/usr/bin/env bash
            sleep 30 &
            printf 'before the interrupt\n'
            EOF
            chmod +x bin/emit-and-leave

            patchShebangs bin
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
            source $ccp_script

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

            SECONDS=0
            ccp seq 200000 | head -n 1 >/dev/null
            [ "\$SECONDS" -lt 20 ] || { echo "$shell_bin: ccp hangs when its reader stops early" >&2; exit 1; }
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

              for run in emit-and-wait emit-on-interrupt emit-and-leave; do
                printf 'source %s\nccp %s\n' "$ccp_script" "$run" >interrupt.sh
                : >"$CLIPBOARD_FILE"
                : >interrupt.txt
                set -m
                "$shell_bin" interrupt.sh >interrupt.txt &
                set +m
                for _ in $(seq 100); do
                  # tee writes to the terminal first, so look at its file.
                  if grep -qs 'before the interrupt' "$TMPDIR"/ccp.* /dev/null; then break; fi
                  sleep 0.1
                done
                SECONDS=0
                # Ctrl+C reaches the whole process group.
                kill -INT -- "-$!"
                while [ -n "$(jobs -r)" ] && [ "$SECONDS" -lt 20 ]; do
                  sleep 1
                  # Only this one takes another Ctrl+C. It can end before that.
                  [ "$run" != emit-and-leave ] || kill -INT -- "-$!" 2>/dev/null || :
                done
                rc=0
                wait "$!" || rc=$?
                [ "$SECONDS" -lt 20 ] || { echo "$shell_bin: an interrupt did not end $run" >&2; exit 1; }
                [ "$rc" -eq 130 ] || [ "$run" = emit-and-leave ] || { echo "$shell_bin: expected 130 after an interrupt, got $rc" >&2; exit 1; }
                grep -qxF 'before the interrupt' "$CLIPBOARD_FILE" || { echo "$shell_bin: an interrupt of $run left the clipboard as it was" >&2; exit 1; }
                [ "$run" != emit-on-interrupt ] || grep -qxF 'after the interrupt' "$CLIPBOARD_FILE" || { echo "$shell_bin: the output after an interrupt is not in the clipboard" >&2; exit 1; }
              done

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
