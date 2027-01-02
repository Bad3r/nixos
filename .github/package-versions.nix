# The version of every package in the hosts' programs.<name>.extended rows,
# system packages, home packages and fonts, and of their kernels. The key is the
# package's own name. <name> is a second key only when nixpkgs gives it to the
# same package: programs.rip installs trash-cli, for example. A reader closes
# issues on these versions, so anything ambiguous is left out.
configurations:
let
  inherit (builtins)
    attrNames
    attrValues
    concatMap
    filter
    groupBy
    isString
    length
    listToAttrs
    mapAttrs
    parseDrvName
    tryEval
    ;
  # A removed option throws, and so does a package that the host refuses, such
  # as an insecure one.
  valueOr =
    default: value:
    let
      result = tryEval value;
    in
    if result.success then result.value else default;

  nameOf = package: valueOr null (package.pname or (parseDrvName (package.name or "")).name);
  # Only a declared version. One parsed from the name can be a wrapper's.
  versionOf = package: valueOr null (package.version or null);
  entryOf = package: {
    name = nameOf package;
    version = versionOf package;
  };

  entriesOf =
    { config, pkgs, ... }:
    let
      programs = filter (name: valueOr false (config.programs.${name} ? extended.package)) (
        attrNames config.programs
      );
      fromProgram =
        name:
        let
          entry = entryOf config.programs.${name}.extended.package;
          isNixpkgsName = pkgs ? ${name} && nameOf pkgs.${name} == entry.name;
        in
        [ entry ]
        ++ (if name != entry.name && isNixpkgsName then [ (entry // { inherit name; }) ] else [ ]);
    in
    concatMap fromProgram programs
    ++ map entryOf (
      config.environment.systemPackages ++ config.fonts.packages ++ [ config.boot.kernelPackages.kernel ]
    )
    ++ concatMap (user: map entryOf user.home.packages) (attrValues (config.home-manager.users or { }));
  entries = concatMap entriesOf (attrValues configurations);
  isVersioned =
    entry: isString entry.name && entry.name != "" && isString entry.version && entry.version != "";
  versioned = filter isVersioned entries;

  versionsByName = mapAttrs (_: group: attrNames (groupBy (entry: entry.version) group)) (
    groupBy (entry: entry.name) versioned
  );
  names = attrNames versionsByName;
  hasOneVersion = name: length versionsByName.${name} == 1;
in
{
  packages = listToAttrs (
    map (name: {
      inherit name;
      value = builtins.head versionsByName.${name};
    }) (filter hasOneVersion names)
  );
  withoutVersion = length entries - length versioned;
  conflicting = filter (name: !hasOneVersion name) names;
}
