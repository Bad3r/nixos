# Evaluate one group of checks, then build its runtime checks from their store
# paths. modules/configurations/nixos.nix registers every host toplevel in
# checks. Each group is its own process, so that CI evaluates them in parallel
# and none holds every system in memory.
group: checks:
let
  allNames = builtins.attrNames checks;
  hosts = builtins.filter (name: builtins.match "configurations/nixos/.+" name != null) allNames;
  # The first match wins. A check that matches none is in `packages`, so a new
  # check is evaluated without an entry here. check.yml spreads the groups over
  # its jobs, and .github/tests/check-compliance.nix fails when it omits one.
  patterns = [
    {
      group = "vms-sandbox";
      pattern = "sbx-.+|blocked-domains.*|ipv6-loopback-only|whatsappgo-isolation|songbird/(vault76|qbittorrent-login)";
    }
    {
      group = "vms-workloads";
      pattern = "workloads-.+";
    }
    # Evaluates songbird four times over.
    {
      group = "host-variants";
      pattern = "xdg-file-manager-defaults";
    }
    {
      group = "hosts";
      pattern = "configurations/nixos/.+|host-.+|songbird/.+";
    }
  ];
  fallback = "packages";
  groups = map (entry: entry.group) patterns ++ [ fallback ];
  # From the name alone: reading a check can already evaluate a whole host.
  groupOf =
    name:
    let
      matches = builtins.filter (entry: builtins.match entry.pattern name != null) patterns;
    in
    if matches == [ ] then fallback else (builtins.head matches).group;
  names = builtins.filter (name: groupOf name == group) allNames;
  runtimeNames = builtins.filter (
    name: (checks.${name}.runtimeCheck or false) || builtins.match "script-tests-.*" name != null
  ) names;
  runtimeTarget =
    name:
    let
      check = checks.${name};
      # Match flake installables' output selection when using a store path.
      outputs =
        if check.outputSpecified or false then
          [ check.outputName ]
        else
          check.meta.outputsToInstall or [ "out" ];
    in
    if outputs == [ ] then
      throw "runtime check ${name} selects no outputs"
    else
      "${check.drvPath}^${builtins.concatStringsSep "," outputs}";
in
if hosts == [ ] then
  throw "no nixosConfigurations checks found"
else if !(builtins.elem group groups) then
  throw "unknown check group ${group}"
else if names == [ ] then
  throw "no checks found in group ${group}"
else if group == fallback && runtimeNames == [ ] then
  throw "no runtime checks found"
else
  {
    checks = builtins.listToAttrs (
      map (name: {
        inherit name;
        value = checks.${name}.drvPath;
      }) names
    );
    inherit allNames groups hosts;
    runtimeChecks = builtins.listToAttrs (
      map (name: {
        inherit name;
        value = runtimeTarget name;
      }) runtimeNames
    );
  }
