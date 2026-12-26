{
  config,
  inputs,
  lib,
  ...
}:
{
  perSystem =
    { pkgs, ... }:
    let
      homeDirectory = "/tmp/zsh-check";
      netrcFile = "${homeDirectory}/run/nix-netrc";

      hm = inputs.home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        extraSpecialArgs = {
          inherit inputs;
          # The gates that carry zsh code. Alias groups only add strings, so their gates stay off.
          osConfig = {
            nix.settings.netrc-file = netrcFile;
            programs = {
              libnotify.extended.enable = true;
              forgit.extended = {
                enable = true;
                package = pkgs.zsh-forgit;
              };
              lazygit.extended = {
                enable = true;
                package = pkgs.lazygit;
              };
              kitty.extended.enable = true;
            };
          };
        };
        modules = [
          config.flake.homeManagerModules.zsh
          # Its `lg` wrapper is an autoloaded function of its own.
          config.flake.homeManagerModules.apps.lazygit
          # Same for its `kssh` wrapper.
          config.flake.homeManagerModules.apps.kitty
          {
            home = {
              inherit homeDirectory;
              username = "zsh-check";
              stateVersion = (lib.importJSON "${inputs.home-manager}/release.json").release;
              enableNixpkgsReleaseCheck = false;
            };
          }
        ];
      };

      siteFunctionNames = lib.attrNames hm.config.programs.zsh.siteFunctions;
    in
    {
      # `zsh -n` catches syntax errors; the interactive start catches what only fails at run
      # time: a missing plugin file, a compdef before compinit, an option zsh rejects.
      checks."shell/zsh-startup" =
        pkgs.runCommand "zsh-startup-check"
          {
            # Opts this check into the build step in .github/workflows/check.yml.
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.zsh
              pkgs.libnotify
              pkgs.util-linux
            ];
          }
          ''
            files=${hm.config.home-files}
            profile=${hm.config.home.path}

            for file in "$files/.zshenv" "$files/.config/zsh/.zshenv" "$files/.config/zsh/.zshrc"; do
              zsh -n "$file"
            done
            for name in ${lib.escapeShellArgs siteFunctionNames}; do
              zsh -n "$profile/share/zsh/site-functions/$name"
            done

            # The path is fixed at eval time. Outside the sandbox's private /tmp, a leftover or
            # planted directory makes mkdir fail instead of being reused or written through.
            if ! mkdir -m 700 -- ${homeDirectory} 2>/dev/null; then
              echo "shell/zsh-startup: ${homeDirectory} already exists; this check needs the sandbox's private /tmp" >&2
              exit 1
            fi
            trap 'rm -rf -- ${homeDirectory}' EXIT
            cp -rs "$files"/. ${homeDirectory}/
            chmod -R u+w ${homeDirectory}
            HOME=${homeDirectory} NIX_PROFILES="$profile" TERM=xterm-256color \
              zsh -i -c exit 2> startup.log
            if [ -s startup.log ]; then
              cat startup.log >&2
              exit 1
            fi

            # cp shows progress in a terminal and is the plain cp everywhere else.
            cp_is() { HOME=${homeDirectory} NIX_PROFILES="$profile" TERM=xterm-256color "$@"; }
            cp_is script -qec 'zsh -i -c "functions cp; alias cp"' /dev/null \
              < /dev/null > cp-terminal.log
            grep -q 'bin/cp-progress "$@"' cp-terminal.log
            grep -q "cp='cp -a'" cp-terminal.log
            cp_is zsh -i -c 'functions cp || alias cp' > cp-plain.log
            [ "$(cat cp-plain.log)" = "cp='cp -a'" ]

            # The GitHub token goes to Nix's netrc file and never into the environment.
            netrc=${netrcFile}
            mkdir -m 700 ${homeDirectory}/run ${homeDirectory}/bin
            printf '%s\n' '#!/bin/sh' '[ -z "$GH_TOKEN" ] || exit 9' 'cat ${homeDirectory}/token' \
              > ${homeDirectory}/bin/gh
            chmod +x ${homeDirectory}/bin/gh
            start_shell() {
              HOME=${homeDirectory} NIX_PROFILES="$profile" TERM=xterm-256color GH_TOKEN=project-token \
                PATH="${homeDirectory}/bin:$PATH" zsh -i -c 'env; typeset' > shell-state.log
              if grep -E 'dummy-(one|two)' shell-state.log; then
                echo "shell/zsh-startup: the shell state holds the GitHub token" >&2
                exit 1
              fi
            }
            wait_for() {
              for _ in $(seq 100); do
                if "$@"; then return 0; fi
                sleep 0.1
              done
              echo "shell/zsh-startup: timed out waiting for: $*" >&2
              exit 1
            }
            netrc_gone() { [ ! -e "$netrc" ]; }

            echo dummy-one > ${homeDirectory}/token
            start_shell
            [ "$(stat -c %a "$netrc")" = 600 ]
            [ "$(grep -c 'login x-access-token password dummy-one$' "$netrc")" = 2 ]
            echo dummy-two > ${homeDirectory}/token
            start_shell
            wait_for grep -q 'password dummy-two$' "$netrc"
            [ "$(stat -c %a "$netrc")" = 600 ]
            # A locked keyring: no token, but gh still lists the account.
            mkdir -p ${homeDirectory}/.config/gh
            echo 'github.com:' > ${homeDirectory}/.config/gh/hosts.yml
            rm ${homeDirectory}/token
            start_shell
            sleep 1
            grep -q 'password dummy-two$' "$netrc"
            # Logged out of gh.
            echo '{}' > ${homeDirectory}/.config/gh/hosts.yml
            start_shell
            wait_for netrc_gone

            mkdir -p ${homeDirectory}/mktmpdir-parent/child
            ln -s mktmpdir-parent/child ${homeDirectory}/mktmpdir-link
            mktmpdir_out=$(HOME=${homeDirectory} NIX_PROFILES="$profile" zsh <<'ZEOF'
            set -eu
            fpath=("$NIX_PROFILES/share/zsh/site-functions" $fpath)
            autoload -Uz mktmpdir
            cd -- "$HOME"
            mktmpdir mktmpdir-link/..
            ZEOF
            )
            created_dir=$(printf '%s\n' "$mktmpdir_out" | sed -n 's/^\[i\] //p')
            [[ "$created_dir" == ${homeDirectory}/mktmpdir-parent/* ]]
            [[ ! -e "$created_dir" ]]
            [[ "$(ls -A ${homeDirectory}/mktmpdir-parent)" == child ]]

            HOME=${homeDirectory} NIX_PROFILES="$profile" LC_ALL=C.UTF-8 zsh <<'ZEOF'
            set -eu
            fpath=("$NIX_PROFILES/share/zsh/site-functions" $fpath)
            autoload -Uz urldecode
            [[ $(urldecode '%2Dn') == '-n' ]]
            [[ $(urldecode '100%') == '100%' ]]
            pct=$(urldecode '100%')
            [[ ''${#pct} -eq 4 ]]
            [[ $(urldecode '100%done') == '100%done' ]]
            [[ $(urldecode 'hello%0A'; print -n X) == $'hello\n\nX' ]]
            [[ $(urldecode 'a%2520b') == 'a%20b' ]]
            [[ $(urldecode 'a\nb') == 'a\nb' ]]
            [[ $(urldecode 'a\%20b') == 'a\ b' ]]
            [[ $(urldecode 'r%C3%A9sum%C3%A9') == 'résumé' ]]
            [[ $(urldecode 'a%0Ab%09c') == $'a\nb\tc' ]]
            match=(saved) mbegin=(3) mend=(7)
            urldecode '%41' >/dev/null
            [[ $match[1] == saved && $mbegin[1] == 3 && $mend[1] == 7 ]]
            autoload -Uz urlencode
            [[ $(urlencode $'a\nb\tc') == 'a%0Ab%09c' ]]
            [[ $(urlencode -n) == '-n' ]]
            [[ $(urlencode -e) == '-e' ]]
            [[ $(urlencode "hello" "-r") == 'hello+-r' ]]
            [[ $(urlencode -- -r) == '-r' ]]
            [[ $(urlencode -- --) == '--' ]]
            [[ $(urlencode -P "a b") == 'a%20b' ]]
            [[ $(urlencode -rP "a b=") == 'a%20b%3D' ]]
            [[ $(urlencode -) == '-' ]]
            [[ $(urlencode "-rate=5") == '-rate=5' ]]
            [[ $(urldecode "$(urlencode $'a\tb\nc')") == $'a\tb\nc' ]]
            ZEOF

            touch "$out"
          '';
    };
}
