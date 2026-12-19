# Mirror CLI settings from _settings.nix that have verified Hub userSettings
# equivalents. Commenting out a CLI key drops its Hub mirror too, and unmapped
# values fail evaluation instead of drifting silently.
{ lib, cliSettings }:
let
  mapCliToHub =
    setting: mapping: value:
    let
      key = if builtins.isBool value then (if value then "true" else "false") else value;
    in
    assert lib.assertMsg (
      mapping ? ${key}
    ) "antigravity-cli: no verified Hub mapping for ${setting} = ${builtins.toJSON value}";
    mapping.${key};

  mirror =
    setting: hubKey: f:
    lib.optionalAttrs (cliSettings ? ${setting}) { ${hubKey} = f cliSettings.${setting}; };
in
mirror "toolPermission" "autoExecutionPolicy" (
  mapCliToHub "toolPermission" { always-proceed = "CASCADE_COMMANDS_AUTO_EXECUTION_EAGER"; }
)
// mirror "notifications" "enableSoundsForSpecialEvents" lib.id
// mirror "enableTerminalSandbox" "enableTerminalSandbox" lib.id
// mirror "allowNonWorkspaceAccess" "nonWorkspaceFileAccessPolicy" (
  mapCliToHub "allowNonWorkspaceAccess" { "true" = "AGENT_SETTING_POLICY_ALLOW"; }
)
// mirror "toolPermission" "permissionPreset" (
  mapCliToHub "toolPermission" { always-proceed = "AGENT_PERMISSION_PRESET_TURBO"; }
)
// mirror "queuedMessages" "queuedMessageDeliveryStrategy" (
  mapCliToHub "queuedMessages" {
    queue = "MESSAGE_DELIVERY_STRATEGY_WHEN_IDLE";
    send-immediately = "MESSAGE_DELIVERY_STRATEGY_NEXT_INVOCATION";
  }
)
// mirror "verbosity" "verboseConversationSteps" (v: v == "high")
