/*
  Package: herdr-app
  Description: Herdr desktop app for terminals and coding agents.
  Homepage: https://github.com/herdrdev/herdr-app
  Documentation: https://github.com/herdrdev/herdr-app/tree/main/docs
  Repository: https://github.com/herdrdev/herdr-app

  Notes:
    * Home Manager links a VS Code Dark 2026 theme and merges it and the Stylix fonts into settings.json.
*/
{ inputs, ... }:
{
  flake.nixosModules.apps.herdr-app =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.herdr-app.extended;
    in
    {
      options.programs.herdr-app.extended = {
        enable = lib.mkEnableOption "the Herdr desktop app";
        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.herdr-app;
          defaultText = lib.literalExpression "inputs.llm-agents.packages.\${system}.herdr-app";
          description = "The Herdr desktop app package to use.";
        };
      };
      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };

  flake.homeManagerModules.apps.herdr-app =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      colors = config.lib.stylix.colors.withHashtag;
      vscode = import ../stylix/_vscode-dark-2026.nix;
      themeName = "vscode-dark-2026";
      dim = vscode."editorLineNumber.foreground";
      # VS Code Dark 2026 (2026-dark.json) over every herdr-app theme token.
      theme = {
        background = colors.base00; # editor.background
        foreground = colors.base05; # editor.foreground
        selection = vscode."editor.selectionBackground";
        cursor = colors.base05; # editorCursor.foreground
        colors = {
          inherit (vscode) foreground;
          surface = colors.base00; # editor.background
          chrome = colors.base01; # sideBar.background
          canvas = colors.base01; # panel.background
          popover = vscode."editorWidget.background";
          raised = vscode."checkbox.background";
          hover = "#ffffff14"; # list.hoverBackground
          selected = "#ffffff22"; # list.activeSelectionBackground
          border = colors.base02; # widget.border
          input = vscode."input.border";
          muted = colors.base04; # descriptionForeground
          inherit dim;
          accent = vscode."statusBarItem.prominentBackground";
          accent_foreground = vscode."button.foreground";
          solid = vscode."button.background";
          solid_foreground = vscode."button.foreground";
          ring = "${vscode."statusBarItem.prominentBackground"}b3"; # focusBorder
          working = vscode."list.warningForeground";
          blocked = vscode.errorForeground;
          done = vscode."charts.blue";
          idle = dim;
          unknown = dim;
        };
      };
      # The ANSI colors come from the GitHub Dark palette that Kitty uses.
      themeFile =
        pkgs.runCommand "herdr-app-${themeName}.json"
          {
            nativeBuildInputs = [ pkgs.jq ];
            theme = builtins.toJSON theme;
            kittyTheme = "${pkgs.kitty-themes}/share/kitty-themes/themes/GitHub_Dark.conf";
          }
          ''
            jq --null-input --raw-input --argjson theme "$theme" '
              [inputs | capture("^color(?<i>[0-9]+)\\s+(?<c>#[0-9a-fA-F]{6})") | {i: (.i | tonumber), c}]
              | sort_by(.i)
              | if map(.i) == [range(16)] then $theme + {ansi: map(.c)}
                else error("expected color0 to color15 in GitHub_Dark.conf") end
            ' "$kittyTheme" >"$out"
          '';
      managedSettings = (pkgs.formats.json { }).generate "herdr-app-settings.json" {
        theme = themeName;
        appearance = if config.stylix.polarity == "light" then "light" else "dark";
        font = config.stylix.fonts.monospace.name;
        ui_font = config.stylix.fonts.sansSerif.name;
      };
      # herdr-app rewrites settings.json (zoom, sounds, connection choices), so
      # the managed keys are merged into the file instead of linking it.
      applySettings = pkgs.writeShellApplication {
        name = "herdr-app-apply-settings";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.jq
          osConfig.programs.herdr-app.extended.package
        ];
        text = ''
          dir=$1
          settings=$dir/settings.json
          failed=0

          # Applies jq's output to $1's resolved target, keeping its mode. A
          # concurrent write by the app makes the next attempt start over.
          rewrite() {
            local target snapshot tmp attempt
            target=$(realpath -m -- "$1") || return 1
            shift
            for attempt in 1 2 3; do
              snapshot=$(mktemp "$target.XXXXXX") || return 1
              if ! tmp=$(mktemp "$target.XXXXXX"); then
                rm -f -- "$snapshot"
                return 1
              fi
              if ! cp -- "$target" "$snapshot" ||
                ! jq "$@" "$snapshot" >"$tmp" ||
                ! chmod --reference="$target" -- "$tmp"; then
                rm -f -- "$snapshot" "$tmp"
                return 1
              fi
              if cmp -s -- "$snapshot" "$target"; then
                rm -f -- "$snapshot"
                mv -f -- "$tmp" "$target" || return 1
                return 0
              fi
              rm -f -- "$snapshot" "$tmp"
              echo "herdr-app: $target changed during attempt $attempt; retrying" >&2
            done
            echo "herdr-app: $target kept changing; left as is" >&2
            return 1
          }

          mkdir -p "$dir"
          if [ -e "$settings" ]; then
            if [ ! -r "$settings" ]; then
              echo "herdr-app: cannot read $settings" >&2
              exit 1
            fi
            if ! jq -e 'type == "object"' "$settings" >/dev/null 2>&1; then
              stamp=$(date +%Y%m%dT%H%M%S)
              backup=$settings.$stamp.hm.bk
              n=0
              while [ -e "$backup" ] || [ -L "$backup" ]; do
                n=$((n + 1))
                backup=$settings.$stamp-$n.hm.bk
              done
              echo "herdr-app: $settings is not a JSON object; moving it to $backup" >&2
              mv -T -- "$settings" "$backup"
            fi
          fi

          # Creating the file also skips the app's first-start zoom, whose write
          # would drop the managed keys.
          if [ ! -e "$settings" ]; then
            install -m 644 ${managedSettings} "$settings"
          elif ! jq -e --slurpfile managed ${managedSettings} \
            '. as $s | $managed[0] | to_entries | all(.value == $s[.key])' "$settings" >/dev/null; then
            # shellcheck disable=SC2016
            rewrite "$settings" --slurpfile managed ${managedSettings} '. + $managed[0]' || failed=1
          fi

          # A theme picked in the app is saved per layout and wins over settings.json.
          picked=()
          for state in "$dir"/layouts/.state/*.json; do
            [ -f "$state" ] || continue
            if jq -e 'type == "object" and has("theme")' "$state" >/dev/null 2>&1; then
              if rewrite "$state" 'del(.theme)'; then
                picked+=("$(basename "$state" .json)")
              else
                failed=1
              fi
            fi
          done

          # An open window keeps the pick of its shown layout in memory and saves
          # it again, so it gets the managed theme through its control socket.
          if [ "''${#picked[@]}" -gt 0 ] && [ -S "$dir/herdr-app.sock" ]; then
            export HERDR_APP_HOME=$dir
            if ! status=$(timeout 40 herdr-app status 2>/dev/null); then
              echo "herdr-app: no answer from the open window; restart Herdr if it still shows a picked theme" >&2
              exit "$failed"
            fi
            shown=$(jq -r '.layout // empty' <<<"$status")
            for name in "''${picked[@]}"; do
              if [ "$name" = "$shown" ] &&
                ! timeout 40 herdr-app 'do' app.theme --name ${themeName} >/dev/null; then
                echo "herdr-app: the open window kept its picked theme; restart Herdr to use ${themeName}" >&2
              fi
            done
          fi
          exit "$failed"
        '';
      };
    in
    {
      config = lib.mkIf osConfig.programs.herdr-app.extended.enable {
        xdg.configFile."herdr-app/themes/${themeName}.json".source = themeFile;
        home.activation.herdr-app-settings = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if ! run ${lib.getExe applySettings} ${lib.escapeShellArg "${config.xdg.configHome}/herdr-app"}; then
            warnEcho "herdr-app: applying the managed theme and fonts failed; see the error above"
          fi
        '';
      };
    };
}
