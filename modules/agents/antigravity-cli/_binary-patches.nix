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
    # Routes RawContent prompt sections (browser, computer-use, image, research,
    # and plan-execute protocols) through TEMPLATE_DATA_DIR with built-in fallbacks.
    "rawprompts"
  ];
in
{
  inherit patchSets;

  patchAgy =
    {
      pkgs,
      patchGravity,
      package,
      patches,
    }:
    patchGravity.lib.patchAgy {
      inherit pkgs package patches;
      wrapTemplates = false;
    };
}
