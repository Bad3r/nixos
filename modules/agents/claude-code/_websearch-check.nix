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
    literals=(${lib.escapeShellArgs literals})
    plugin=${plugin}

  ''
  + builtins.readFile ./_websearch-check.sh;
}
