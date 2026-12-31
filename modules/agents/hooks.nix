# Agent tool hooks shared by harnesses. Each file in hooks/ adds a
# spec to _internal.hooks.raw; a harness installs every hook that carries its
# block (e.g. claude/codex). New hooks need no per-client wiring.
#
# tests.deny/tests.ask/tests.allow/tests.abstain are PreToolUse payloads, or
# one-line strings fed verbatim for malformed input; each hook with tests gets
# checks."agents/hooks/<name>", which compares them against the decision or
# permissionDecision the hook prints. No output counts as allow for Claude and
# Codex, and as abstain for Antigravity, where an explicit allow auto-approves
# and only zero-byte stdout abstains.
{ config, lib, ... }:
let
  registry = import ./_registry.nix { inherit lib; };
  inherit (registry) validClients;
  validateAllowedFields = registry.validateAllowedFields "hook";

  rawHooks = config.flake.lib.agents._internal.hooks.raw;

  validateHookSpec =
    registryKey: spec:
    let
      validatedSpec = validateAllowedFields "'${registryKey}'" (
        [
          "name"
          "event"
          "timeout"
          "package"
          "tests"
        ]
        ++ validClients
      ) spec;
      presentClients = lib.filter (client: validatedSpec ? ${client}) validClients;
    in
    if (validatedSpec.name or null) != registryKey then
      throw "Agent hook registry key '${registryKey}' must match hook name '${validatedSpec.name or ""}'"
    else if !(builtins.isString (validatedSpec.event or null) && validatedSpec.event != "") then
      throw "Agent hook '${registryKey}' requires non-empty string field 'event'"
    else if !(builtins.isFunction (validatedSpec.package or null)) then
      throw "Agent hook '${registryKey}' requires 'package' as a function of pkgs"
    else if
      validatedSpec ? timeout && !(builtins.isInt validatedSpec.timeout && validatedSpec.timeout > 0)
    then
      throw "Agent hook '${registryKey}' field 'timeout' must be a positive integer (seconds)"
    else if presentClients == [ ] then
      throw "Agent hook '${registryKey}' must declare at least one client block: ${lib.concatStringsSep ", " validClients}"
    else if
      validatedSpec ? antigravity
      && validatedSpec.antigravity ? matcher
      && !isAntigravityToolEvent validatedSpec.event
    then
      throw "Agent hook '${registryKey}'.antigravity.matcher is only supported on PreToolUse and PostToolUse events (got '${validatedSpec.event}')"
    else
      validatedSpec
      // lib.genAttrs presentClients (
        client: validateClientBlock registryKey client validatedSpec.${client}
      )
      // lib.optionalAttrs (validatedSpec ? tests) {
        tests = validateTests registryKey validatedSpec.tests;
      };

  validateClientBlock =
    registryKey: client: block:
    let
      context = "'${registryKey}'.${client}";
    in
    if !builtins.isAttrs block then
      throw "Agent hook ${context} must be an attribute set"
    else if block ? matcher && !(builtins.isString block.matcher && block.matcher != "") then
      throw "Agent hook ${context}.matcher must be a non-empty string"
    else
      validateAllowedFields context [ "matcher" ] block;

  validateTests =
    registryKey: tests:
    let
      context = "'${registryKey}'.tests";
      validated = validateAllowedFields context [
        "deny"
        "ask"
        "allow"
        "abstain"
      ] tests;
      badKinds = lib.filter (
        kind:
        !(
          builtins.isList validated.${kind}
          && lib.all (case: builtins.isAttrs case || builtins.isString case) validated.${kind}
        )
      ) (lib.attrNames validated);
    in
    if badKinds != [ ] then
      throw "Agent hook ${context}.${lib.concatStringsSep ", " badKinds} must be a list of payload attribute sets or strings"
    else
      validated;

  compiledHooks = lib.mapAttrs validateHookSpec rawHooks;

  # settings.json shape: { <event> = [ { matcher?; hooks = [ ... ]; } ]; }
  # Antigravity hooks.json keys by hook name; only tool events wrap in { matcher, hooks }.
  isAntigravityToolEvent = event: event == "PreToolUse" || event == "PostToolUse";

  clientHooks =
    client: pkgs:
    let
      hooks = lib.filter (hook: hook ? ${client}) (lib.attrValues compiledHooks);
      handlerFor =
        hook:
        {
          type = "command";
          command = lib.getExe (hook.package pkgs);
        }
        // lib.optionalAttrs (hook ? timeout) { inherit (hook) timeout; };
      entry =
        hook:
        lib.optionalAttrs (hook.${client} ? matcher) { inherit (hook.${client}) matcher; }
        // {
          hooks = [ (handlerFor hook) ];
        };
    in
    if client == "antigravity" then
      lib.listToAttrs (
        map (
          hook:
          let
            handler = handlerFor hook;
          in
          lib.nameValuePair hook.name {
            ${hook.event} =
              if isAntigravityToolEvent hook.event then
                [
                  (
                    lib.optionalAttrs (hook.antigravity ? matcher) { inherit (hook.antigravity) matcher; }
                    // {
                      hooks = [ handler ];
                    }
                  )
                ]
              else
                [ handler ];
          }
        ) hooks
      )
    else
      lib.mapAttrs (_event: map entry) (lib.groupBy (hook: hook.event) hooks);
in
{
  options.flake.lib.agents = {
    _internal.hooks.raw = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Canonical raw hook specifications compiled into harness hook settings.";
    };

    hooks = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Compiled agent hooks (list) and per-harness hook settings (clients.<client> pkgs).";
    };
  };

  config = {
    flake.lib.agents.hooks = {
      list = compiledHooks;
      clients = lib.genAttrs validClients clientHooks;
    };

    perSystem =
      { pkgs, ... }:
      {
        checks = lib.mapAttrs' (
          name: hook:
          let
            cases = pkgs.writeText "agent-hook-${name}-cases.json" (builtins.toJSON hook.tests);
          in
          lib.nameValuePair "agents/hooks/${name}" (
            pkgs.runCommandLocal "agent-hook-${name}-check"
              {
                passthru.runtimeCheck = true;
                nativeBuildInputs = [ pkgs.jq ];
              }
              ''
                hook=${lib.getExe (hook.package pkgs)}
                cases=${cases}

                set -euo pipefail
                fail=0
                for expect in deny ask allow abstain; do
                  while IFS= read -r case; do
                    "$hook" <<<"$case" >hook-out
                    if jq -e 'type == "object" and has("toolCall")' <<<"$case" >/dev/null 2>&1; then
                      # Only zero-byte stdout is known to defer to agy's own permissions.
                      if [ ! -s hook-out ]; then
                        got=abstain
                      else
                        got="$(jq -rs '
                          if length == 1 and (.[0] | type == "object") and ((.[0].decision // "") | type == "string" and length > 0)
                          then .[0].decision | if . == "abstain" then "invalid-decision" else . end
                          else "missing-decision"
                          end
                        ' hook-out)"
                      fi
                    else
                      got="$(jq -rs '.[0].hookSpecificOutput.permissionDecision // "allow"' hook-out)"
                    fi
                    if [ "$got" != "$expect" ]; then
                      echo "expected $expect, got $got: $case" >&2
                      fail=1
                    fi
                  done < <(jq -r ".$expect // [] | .[] | if type == \"string\" then . else tojson end" "$cases")
                done
                [ "$fail" -eq 0 ]
                touch "$out"
              ''
          )
        ) (lib.filterAttrs (_name: hook: hook ? tests) compiledHooks);
      };
  };
}
