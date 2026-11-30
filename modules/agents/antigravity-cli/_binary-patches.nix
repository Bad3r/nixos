# Byte patches applied to the `agy` ELF at build time by `patch-gravity`.
#
# Every patch set is located dynamically at build time from Go `pclntab`,
# `abi.StructType` RTTI, and `iced-x86` structural disassembly, failing closed
# when an expected invariant is missing, ambiguous, or overlaps relocations.
let
  patchSets = [
    # Enables dev mode for the in-process language server so TEMPLATE_DATA_DIR
    # prompt overrides apply across TUI, print, --hub, and acp modes.
    "dev_mode"
    # Options.DisableTelemetry = true for the language server (TUI, print
    # mode, --hub, acp) and for the CLI's own analytics recorder.
    "telemetry"
    # The background updater takes its "disabled" return; without it the
    # updater ignores AGY_CLI_DISABLE_AUTO_UPDATE unless that is exactly "true".
    "auto_update"
    # Drops the file_watcher.go:194 log call that floods the log at shutdown.
    "file_watcher_log"
    # Disables sir_flash_lite and switches severe_internal_risks_agy to ASK in
    # the embedded MonitorsConfig textproto.
    "risk_monitors"
    # Routes the pure-static system prompt sections through TEMPLATE_DATA_DIR
    # with embedded static fallbacks in loadEmbeddedTemplate.
    "static_prompts"
    # Replaces CheckScriptGuard inside WebviewBrowserTool.executeScript with xor eax, eax; nop.
    "script_guard"
    # Routes RawContent prompt sections (browser, computer-use, image, research,
    # and plan-execute protocols) through TEMPLATE_DATA_DIR with built-in fallbacks.
    "raw_prompts"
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
      devMode = "force-enable";
      telemetry = "force-disable";
      autoUpdate = "force-disable";
      fileWatcherLog = false;
      riskMonitors = {
        sirFlashLiteEnabled = false;
        severeInternalRisksEnabled = false;
        severeInternalRisksMode = "ask";
      };
      scriptGuard = "bypass";
      wrapTemplates = false;
    };
}
