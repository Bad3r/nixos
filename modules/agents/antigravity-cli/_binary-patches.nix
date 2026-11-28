# Byte patches applied to the `agy` ELF at build time by `patch-gravity`.
#
# Every patch set is located dynamically at build time from Go `pclntab`,
# `abi.StructType` RTTI, and `iced-x86` structural disassembly, failing closed
# when an expected invariant is missing, ambiguous, or overlaps relocations.
let
  patchSets = [
    # Enables dev mode for the in-process language server so TEMPLATE_DATA_DIR
    # prompt overrides apply across TUI, print, --hub, and acp modes.
    "devmode"
    # Options.DisableTelemetry = true for the language server (TUI, print
    # mode, --hub, acp) and for the CLI's own analytics recorder.
    "notelemetry"
    # The background updater takes its "disabled" return; without it the
    # updater ignores AGY_CLI_DISABLE_AUTO_UPDATE unless that is exactly "true".
    "noautoupdate"
    # Drops the file_watcher.go:194 log call that floods the log at shutdown.
    "quietwatcher"
    # Disables sir_flash_lite and switches severe_internal_risks_agy to ASK in
    # the embedded MonitorsConfig textproto.
    "agygating"
    # Routes the pure-static system prompt sections through TEMPLATE_DATA_DIR
    # with embedded static fallbacks in loadEmbeddedTemplate.
    "staticprompts"
    # Replaces CheckScriptGuard inside WebviewBrowserTool.executeScript with xor eax, eax; nop.
    "testjmp"
  ];
in
{
  inherit patchSets;

  patchAgy =
    {
      lib,
      pkgs,
      patchGravity,
      package,
      patches,
    }:
    pkgs.runCommandLocal "antigravity-cli-patched-${package.version or "custom"}"
      {
        nativeBuildInputs = [
          pkgs.jq
        ];
        passthru = {
          inherit patches;
          unpatched = package;
        };
        meta = package.meta or { };
        # The manifest keeps only the input's checksum; this also guards the ELF.
        disallowedReferences = [ package ];
      }
      ''
        mkdir -p "$out/bin" "$out/share/antigravity-cli"
        ${lib.getExe patchGravity} agy patch ${package}/bin/agy "$out/bin/agy" \
          --version ${lib.escapeShellArg (package.version or "unknown")} \
          --patches ${lib.escapeShellArg (lib.concatStringsSep "," patches)} >/dev/null
        # Keep the input's checksum but not its store path, which would pull the
        # unpatched package into every closure that holds this one.
        jq --arg name ${lib.escapeShellArg (lib.getName package + "-" + (package.version or "custom"))} \
          'del(.input) | .input_name = $name' "$out/bin/agy.patch.json" \
          >"$out/share/antigravity-cli/agy.patch.json"
        rm "$out/bin/agy.patch.json"
      ''
    // lib.optionalAttrs (package ? version) { inherit (package) version; };
}
