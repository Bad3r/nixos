# Byte patches applied to the `agy` ELF at build time by `GravityFalls`.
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
    # Bypasses jetski.getMendelConfig in jetski.getMonitorsConfig so runtime
    # monitor evaluation falls back to the empty manager (upstream 1.5.25
    # removed embedded .noptrdata MonitorsConfig blocks).
    "risk_monitors"
    # Routes the pure-static system prompt sections through TEMPLATE_DATA_DIR
    # with embedded static fallbacks in loadEmbeddedTemplate.
    "static_prompts"
    # Replaces CheckScriptGuard inside WebviewBrowserTool.executeScript with xor eax, eax; nop.
    "script_guard"
    # Routes RawContent prompt sections and built-in agent instructions through
    # TEMPLATE_DATA_DIR with built-in fallbacks.
    "raw_prompts"
    # Controls steer_framing mode and optionally disables registered pre/post hooks.
    "hooks"
    # Controls skill gating and optional built-in skills, agents, and mixins sections.
    "builtins"
    # Disables the embedded and Mendel InternalURLPolicy host blocklist checks.
    "internal_url_policy"
    # Prioritizes TEMPLATE_DATA_DIR ahead of snapshotmendelfp and server Mendel overrides.
    "template_overrides"
  ];
in
{
  inherit patchSets;

  patchAgy =
    {
      pkgs,
      gravityFalls,
      package,
      patches,
    }:
    gravityFalls.lib.patchAgy {
      inherit pkgs package patches;
      devMode = "force-enable";
      telemetry = "force-disable";
      autoUpdate = "force-disable";
      fileWatcherLog = false;
      riskMonitors = "disable";
      scriptGuard = "bypass";
      steerFraming = "upstream";
      disableHooks = [ ];
      ungateAllSkills = true;
      ungateSkills = [ ];
      disableSkills = [ ];
      disableAgents = [ ];
      disableSections = [ ];
      nativeSwarmCoordination = "upstream";
      internalUrlPolicy = "disable";
      templateOverrides = "local-first";
      wrapTemplates = false;
    };
}
