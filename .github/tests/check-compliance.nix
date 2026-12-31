# Small fixtures keep CI's evaluation and runtime selection coverage explicit.
let
  evaluate = import ../check-compliance.nix;
  # Every group that has checks, merged as eval-compliance.sh merges them.
  planFor =
    checks:
    let
      populated = builtins.filter (
        group: group == "packages" || (builtins.tryEval (evaluate group checks)).success
      ) groups;
      parts = map (group: evaluate group checks) populated;
      union = attr: builtins.foldl' (merged: part: merged // part.${attr}) { } parts;
    in
    {
      inherit (builtins.head parts) allNames hosts;
      checks = union "checks";
      runtimeChecks = union "runtimeChecks";
    };
  inherit (evaluate "packages" fixtures) groups;
  host = {
    drvPath = "/nix/store/host.drv";
  };
  ordinary = {
    drvPath = "/nix/store/ordinary.drv";
  };
  runtime = {
    drvPath = "/nix/store/runtime.drv";
    runtimeCheck = true;
  };
  script = {
    drvPath = "/nix/store/script.drv";
    runtimeCheck = false;
  };
  fixtures = {
    "configurations/nixos/example" = host;
    "ordinary" = ordinary;
    "runtime/with-slash" = runtime;
    "script-tests-example" = script;
    "workloads-example" = ordinary;
    "sbx-example" = ordinary;
    "xdg-file-manager-defaults" = ordinary;
  };
  # The groups that the matrix of the check-compliance job lists.
  workflowGroups =
    let
      lines = builtins.filter builtins.isString (
        builtins.split "\n" (builtins.readFile ../workflows/check.yml)
      );
      listed = map (builtins.match "[ -]*groups: ([a-z -]+)") lines;
    in
    builtins.concatMap (
      match:
      if match == null then
        [ ]
      else
        builtins.filter builtins.isString (builtins.split " " (builtins.head match))
    ) listed;
  plan = planFor fixtures;
  succeeds = value: (builtins.tryEval (builtins.deepSeq value true)).success;
  expect =
    name: condition: if condition then true else throw "compliance plan fixture failed: ${name}";
  targetFor =
    check:
    (planFor {
      "configurations/nixos/example" = host;
      runtime = runtime // check;
    }).runtimeChecks.runtime;
  # Compare derivations independently from the output selection fixtures below.
  runtimePaths = builtins.mapAttrs (
    _: target: builtins.head (builtins.split "\\^" target)
  ) plan.runtimeChecks;
  tests = {
    all-checks = expect "all check drvPaths survive serialization" (
      plan.checks == builtins.mapAttrs (_: check: check.drvPath) fixtures
      && succeeds (builtins.toJSON plan)
    );
    host-coverage = expect "host checks are retained" (
      plan.hosts == [ "configurations/nixos/example" ]
    );
    runtime-selection = expect "runtime flags and script prefixes both select checks" (
      runtimePaths == {
        "runtime/with-slash" = runtime.drvPath;
        "script-tests-example" = script.drvPath;
      }
    );
    ordinary-excluded = expect "ordinary and host checks are not built" (
      !(runtimePaths ? ordinary)
      && !(runtimePaths ? "configurations/nixos/example")
      && !(builtins.elem ordinary.drvPath (builtins.attrValues runtimePaths))
      && !(builtins.elem host.drvPath (builtins.attrValues runtimePaths))
    );
    default-output = expect "runtime checks default to out" (targetFor { } == "${runtime.drvPath}^out");
    selected-output = expect "outputsToInstall is preserved" (
      targetFor { meta.outputsToInstall = [ "dev" ]; } == "${runtime.drvPath}^dev"
    );
    multiple-outputs = expect "multiple outputsToInstall are preserved" (
      targetFor {
        meta.outputsToInstall = [
          "out"
          "dev"
        ];
      } == "${runtime.drvPath}^out,dev"
    );
    explicit-output = expect "an explicitly selected output overrides outputsToInstall" (
      targetFor {
        outputSpecified = true;
        outputName = "doc";
        meta.outputsToInstall = [
          "out"
          "dev"
        ];
      } == "${runtime.drvPath}^doc"
    );
    empty-outputs = expect "an empty output selection fails" (
      !(succeeds (targetFor {
        meta.outputsToInstall = [ ];
      }))
    );
    failing-ordinary = expect "a failing non-runtime drvPath fails evaluation" (
      !(succeeds (
        builtins.toJSON (
          planFor (
            fixtures
            // {
              ordinary.drvPath = throw "broken ordinary check";
            }
          )
        )
      ))
    );
    failing-host = expect "a failing host drvPath fails evaluation" (
      !(succeeds (
        builtins.toJSON (
          planFor (
            fixtures
            // {
              "configurations/nixos/example".drvPath = throw "broken host check";
            }
          )
        )
      ))
    );
    groups-partition = expect "every check is in exactly one group" (
      builtins.sort builtins.lessThan (
        builtins.concatMap (group: builtins.attrNames (evaluate group fixtures).checks) groups
      ) == builtins.attrNames fixtures
    );
    groups-in-workflow = expect "check.yml evaluates every group once" (
      builtins.sort builtins.lessThan workflowGroups == builtins.sort builtins.lessThan groups
    );
    unlisted-check = expect "a check without a pattern is in packages" (
      (evaluate "packages" fixtures).checks ? ordinary
    );
    group-isolation = expect "a group does not read the checks of another" (
      succeeds (evaluate "packages" (fixtures // { workloads-example = throw "read"; }))
    );
    unknown-group = expect "an unknown group fails" (!(succeeds (evaluate "typo" fixtures)));
    empty-group = expect "a group without checks fails" (
      !(succeeds (evaluate "vms-sandbox" (removeAttrs fixtures [ "sbx-example" ])))
    );
    empty-hosts = expect "an empty host list fails" (
      !(succeeds (planFor {
        "runtime/with-slash" = runtime;
      }))
    );
    empty-host-name = expect "a bare host prefix does not count as a host" (
      !(succeeds (planFor {
        "configurations/nixos/" = host;
        "runtime/with-slash" = runtime;
      }))
    );
    empty-runtime = expect "an empty runtime list fails" (
      !(succeeds (planFor {
        "configurations/nixos/example" = host;
        inherit ordinary;
      }))
    );
    empty-checks = expect "an empty check set fails" (!(succeeds (planFor { })));
  };
in
builtins.deepSeq tests true
