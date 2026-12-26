# Activation check that the installed Claude Code still matches what the
# kagi-websearch plugin copies from the built-in WebSearch: its nested request's
# prompts and error record, and the plugin API its tests exercise. bun installs
# the latest Claude Code at activation, outside the flake, so this cannot be a
# flake check like Codex's codex/web-run-contract. A mismatch never blocks
# activation: it leaves a report the plugin shows in the status line.
{
  lib,
  pkgs,
  plugin,
}:
let
  source = builtins.readFile "${plugin}/hooks/register.ts";
  literal =
    name:
    let
      found = builtins.match ''.*const ${name} =[[:space:]]*"([^"]*)";.*'' source;
    in
    assert lib.assertMsg (found != null) "kagi-websearch: register.ts no longer defines ${name}";
    builtins.head found;
  literals = map literal [
    "SYSTEM"
    "ASK"
    "ERROR_PREFIX"
  ];
in
pkgs.writeShellApplication {
  name = "claude-code-websearch-check";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.gnugrep
  ];
  text = ''
    claude=$1
    state=''${XDG_STATE_HOME:-}
    [[ $state == /* ]] || state=$HOME/.local/state
    report=$state/kagi-search/claude-code-check.txt

    problems=()
    if binary=$(readlink -e -- "$claude") && [[ -x $binary ]]; then
      # Follow executable #! wrappers transitively (makeWrapper can stack them)
      # so literals in the underlying binary are scanned, while avoiding cycles.
      scanned=()
      queue=("$binary")
      declare -A seen=()
      while ((''${#queue[@]} > 0)); do
        cur=''${queue[0]}
        queue=("''${queue[@]:1}")
        cur=$(readlink -e -- "$cur") || continue
        [[ -n ''${seen[$cur]+x} ]] && continue
        seen[$cur]=1
        scanned+=("$cur")
        if [[ $(head -c 2 -- "$cur") == '#!' ]]; then
          while IFS= read -r named; do
            if [[ -f $named && -x $named ]]; then queue+=("$named"); fi
          done < <(grep -o '/[^[:space:]"'"'"']*' -- "$cur" | sort -u)
        fi
      done
      for text in ${lib.escapeShellArgs literals}; do
        LC_ALL=C grep -qaF -- "$text" "''${scanned[@]}" || problems+=("no longer contains: $text")
      done
      work=$(mktemp -d)
      trap 'rm -rf "$work"' EXIT
      cp -r ${plugin} "$work/plugin"
      chmod -R u+w "$work/plugin"
      # An empty config dir: the user's settings.json sets TMPDIR to the agent
      # scratch root, which can be missing during activation.
      mkdir "$work/config"
      if ! output=$(cd "$work/plugin" && CLAUDE_CONFIG_DIR=$work/config timeout 120 "$binary" plugin test 2>&1); then
        problems+=("claude plugin test failed:" "$(tail -n 20 <<<"$output")")
      fi
    else
      problems+=("no Claude Code executable at $claude")
    fi

    if ((''${#problems[@]})); then
      mkdir -p "''${report%/*}"
      chmod 700 "''${report%/*}"
      {
        "$claude" --version 2>/dev/null || echo "$claude"
        printf '%s\n' "''${problems[@]}"
      } >"$report"
      echo "warning: kagi-websearch: Claude Code no longer matches what the plugin copies; see $report" >&2
    else
      rm -f -- "$report"
    fi
  '';
}
