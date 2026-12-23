/*
  Cache Roots (issue #382)

  Aggregates the heavy derivations that a host switch would otherwise build
  locally into one buildable flake output, `packages.<system>.cache-roots`.
  The cache-push workflow builds this output on CI and pushes its closure to
  the binary cache, so hosts substitute these packages instead of rebuilding
  them after each nixpkgs bump.

  A cache hit requires the exact derivation a consumer evaluates, so each
  entry is sourced where that consumer resolves it: host apps come from the
  option each host installs, and devshell-consumed packages come from the
  perSystem instance that `nix develop` uses. Every registered host on the
  building system contributes its own entries (issue #423), so every app a
  host enables reaches the cache, and a host that turns an app off
  contributes nothing for it.

  The cache is operator-private in use, so unfree packages are published
  alongside free ones; see docs/reference/binary-cache-coverage.md for the
  per-package inventory and the operator runbook.
*/
{ config, lib, ... }:
let
  # Apps published for every host that enables them, gated on
  # programs.<name>.extended.enable and resolved through
  # programs.<name>.extended.package. A name enabled on no host is a throw
  # below rather than a silently absent entry.
  #
  # Each of these modules installs its own extended.package, so that option
  # and not the bare package-set attribute is what a host evaluates. A host
  # overriding it keeps extended.enable = true, so reading the attribute
  # instead would leave the gate green while publishing a derivation nobody
  # builds, and the symptom would be a cache miss rather than an error.
  #
  # tor-browser and mullvad-browser stay out: nixpkgs sets
  # allowSubstitutes = false on the derivation that carries the build, so
  # hosts rebuild them whatever the cache holds. Entries whose outer wrapper
  # sets the same flag over a substitutable closure (electron-mail, upscayl,
  # vscode-fhs) belong here, because the closure underneath is the expensive
  # half.
  #
  # Names are the attributes hosts install, which is not always the attribute
  # that shares the app's common name: vscode-fhs and ventoy-full are what
  # modules/apps/ enables, and the bare vscode and ventoy attributes are
  # derivations no host consumes.
  hostPackageNames = [
    "browser-fetch"
    "burpsuite"
    "charles"
    "czkawka-cli"
    "dropbox"
    "electron-mail"
    "firefoxpwa"
    "google-chrome"
    "john"
    "kagi-search"
    "obsidian"
    "p7zip-rar"
    "planify"
    "podman-desktop"
    "proton-vpn"
    "radicle-desktop"
    "radicle-node"
    "searchfox-cli"
    "source-map-explorer"
    "tweakcc"
    "upscayl"
    "ventoy-full"
    "veracrypt"
    "vscode-fhs"
    "wappalyzer-next"
    "webex"
  ];

  nvidiaLoaded = hostConfig: lib.elem "nvidia" hostConfig.services.xserver.videoDrivers;

  # cacheRoots is free-form host-registry data. NVIDIA hosts must choose this
  # explicit Boolean so a lost exception cannot silently publish a module that
  # has no substituter. All declared keys are checked on every host.
  cacheRootPolicyKeys = [ "nvidiaKernelModules" ];
  nvidiaKernelModulesCachePolicy =
    hostName: nvidiaEnabled: hostFlags:
    let
      rawPolicy = hostFlags.cacheRoots or { };
      policy =
        if builtins.isAttrs rawPolicy then
          rawPolicy
        else
          throw "cache-roots: flake.lib.nixos.hosts.${hostName}.cacheRoots must be an attrset";
      unknown = lib.subtractLists cacheRootPolicyKeys (lib.attrNames policy);
      value =
        policy.nvidiaKernelModules or (
          if nvidiaEnabled then
            throw "cache-roots: flake.lib.nixos.hosts.${hostName}.cacheRoots.nvidiaKernelModules must be set to true or false for an NVIDIA-enabled host"
          else
            true
        );
    in
    if unknown != [ ] then
      throw "cache-roots: flake.lib.nixos.hosts.${hostName}.cacheRoots has unknown key(s): ${lib.concatStringsSep ", " unknown}"
    else if !builtins.isBool value then
      throw "cache-roots: flake.lib.nixos.hosts.${hostName}.cacheRoots.nvidiaKernelModules must be a Boolean"
    else
      value;

  nvidiaKernelModulesCachePolicyFor =
    hostName: hostConfig:
    nvidiaKernelModulesCachePolicy hostName (nvidiaLoaded hostConfig) (
      config.flake.lib.nixos.hosts.${hostName} or { }
    );

  nvidiaKernelModulesCached =
    { hostName, hostConfig, ... }:
    let
      nvidiaEnabled = nvidiaLoaded hostConfig;
      policy = nvidiaKernelModulesCachePolicyFor hostName hostConfig;
    in
    builtins.seq policy (nvidiaEnabled && policy);

  nvidiaKernelModulesPolicyTestCases = [
    {
      name = "non-NVIDIA host with no policy";
      nvidiaEnabled = false;
      hostFlags = { };
      expected = true;
    }
    {
      name = "NVIDIA host with explicit inclusion";
      nvidiaEnabled = true;
      hostFlags.cacheRoots.nvidiaKernelModules = true;
      expected = true;
    }
    {
      name = "NVIDIA host with explicit exclusion";
      nvidiaEnabled = true;
      hostFlags.cacheRoots.nvidiaKernelModules = false;
      expected = false;
    }
    {
      name = "NVIDIA host with no policy";
      nvidiaEnabled = true;
      hostFlags = { };
      expectFailure = true;
    }
    {
      name = "NVIDIA host with an empty policy";
      nvidiaEnabled = true;
      hostFlags.cacheRoots = { };
      expectFailure = true;
    }
    {
      name = "misspelled policy key";
      nvidiaEnabled = true;
      hostFlags.cacheRoots.nvidiaKernelModule = false;
      expectFailure = true;
    }
    {
      name = "unknown policy key alongside valid policy";
      nvidiaEnabled = true;
      hostFlags.cacheRoots = {
        nvidiaKernelModules = false;
        nvidiaKernelModule = false;
      };
      expectFailure = true;
    }
    {
      name = "non-Boolean policy value";
      nvidiaEnabled = true;
      hostFlags.cacheRoots.nvidiaKernelModules = "false";
      expectFailure = true;
    }
    {
      name = "non-attrset policy";
      nvidiaEnabled = true;
      hostFlags.cacheRoots = "false";
      expectFailure = true;
    }
  ];
  nvidiaKernelModulesPolicyTestFailures = lib.filter (
    test:
    let
      result = builtins.tryEval (
        let
          value = nvidiaKernelModulesCachePolicy "fixture" test.nvidiaEnabled test.hostFlags;
        in
        builtins.deepSeq value value
      );
    in
    if test.expectFailure or false then
      result.success
    else
      !result.success || result.value != test.expected
  ) nvidiaKernelModulesPolicyTestCases;

  # Packages the bare package-set attribute never produces, or that never
  # reach environment.systemPackages at all. Each entry resolves the package
  # from the host config and states the condition under which the host
  # actually installs it. `path` is a function receiving `{ hostConfig, hostPkgs }`
  # rather than an option path because resolving can mean reaching past the
  # option into the value it holds, selecting from the host package set, or
  # choosing between derivations by another option's value.
  #
  # The condition is explicit rather than derived from the option path
  # because these options do not share one shape. nemo.extended.finalPackage
  # is assigned inside `config = lib.mkIf cfg.enable` and is undefined when
  # the module is off, so its sibling `enable` is the real signal.
  # hardware.nvidia.package and programs.steam.package carry upstream defaults
  # and stay defined on hosts that never install them, so no sibling
  # extended.enable is readable there; services.xserver.videoDrivers and the
  # upstream programs.steam.enable are what actually install them.
  hostOptionPackages = {
    nemo-with-extensions = {
      path = { hostConfig, ... }: hostConfig.programs.nemo.extended.finalPackage;
      installed = { hostConfig, ... }: hostConfig.programs.nemo.extended.enable;
    };
    nvidia-x11 = {
      path = { hostConfig, ... }: hostConfig.hardware.nvidia.package;
      installed = { hostConfig, ... }: nvidiaLoaded hostConfig;
    };
    # Two derivations hanging off hardware.nvidia.package rather than outputs
    # of it, so linking every output does not reach them.
    #
    # The kernel module is the expensive half of the driver, and which
    # derivation carries it depends on the module flavor: upstream's
    # `useOpenModules = cfg.open == true` selects `open` over `mod` for
    # boot.extraModulePackages. Selecting the same way keeps the entry
    # publishing whatever the host installs. Gating on one flavor instead would
    # drop coverage silently on a host that flips
    # `hardware.nvidia.open`, which modules/hardware/nvidia-gpu.nix documents as
    # required on Blackwell and newer, and a symmetric second entry cannot exist
    # while no host sets it: the unused-name throw below would abort on it.
    #
    # A host registry policy can keep this installed module out of published
    # cache roots when its kernel is host-specific and has no substituter.
    #
    # `settings` is nvidia-settings, which upstream adds to
    # environment.systemPackages under hardware.nvidia.nvidiaSettings.
    nvidia-kernel-modules = {
      path =
        { hostConfig, ... }:
        if hostConfig.hardware.nvidia.open == true then
          hostConfig.hardware.nvidia.package.open
        else
          hostConfig.hardware.nvidia.package.mod;
      installed = nvidiaKernelModulesCached;
    };
    nvidia-settings = {
      path = { hostConfig, ... }: hostConfig.hardware.nvidia.package.settings;
      installed =
        { hostConfig, ... }: nvidiaLoaded hostConfig && hostConfig.hardware.nvidia.nvidiaSettings;
    };
    # modules/apps/steam.nix installs nothing itself: it sets
    # programs.steam.enable with extraCompatPackages and extraPackages, and
    # upstream's programs.steam.package carries an `apply` that re-overrides
    # the FHS env with both lists. The applied value is what upstream puts in
    # environment.systemPackages, and proton-ge-bin, dwarfs, fuse-overlayfs,
    # and protonup-rs live inside it; pkgs.steam is a different derivation
    # missing exactly the part that costs a switch.
    steam = {
      path = { hostConfig, ... }: hostConfig.programs.steam.package;
      installed = { hostConfig, ... }: hostConfig.programs.steam.enable;
    };
    # Upstream's virtualisation.podman.package re-overrides the package with
    # extraRuntimes (gvisor here) and systemd, which rebuilds podman itself.
    podman = {
      path = { hostConfig, ... }: hostConfig.virtualisation.podman.package;
      installed = { hostConfig, ... }: hostConfig.virtualisation.podman.enable;
    };
    # Bad3r/nixpkgs diverges gnome-keyring (version 51.1, systemd enabled,
    # doCheck = true), so cache.nixos.org never serves it. The NixOS module
    # exposes no .package option and installs pkgs.gnome-keyring directly.
    gnome-keyring = {
      path = { hostPkgs, ... }: hostPkgs.gnome-keyring;
      installed = { hostConfig, ... }: hostConfig.services.gnome.gnome-keyring.enable;
    };
    # Bad3r/nixpkgs bumps github-mcp-server ahead of cache.nixos.org for
    # pull_request_artifacts support (v2.3.0+).
    github-mcp-server = {
      path = { hostPkgs, ... }: hostPkgs.github-mcp-server;
      installed =
        { hostConfig, ... }:
        lib.any (app: lib.attrByPath [ "programs" app "extended" "enable" ] false hostConfig) [
          "antigravity-cli"
          "antigravity-hub"
          "claude-code"
          "codex"
        ];
    };
  };

  appEnabled =
    hostConfig: name: ((hostConfig.programs.${name} or { }).extended or { }).enable or false;

  # shareCommon = false hosts (libvirt guests) have no app modules, so the
  # option paths above do not exist there.
  appHosts = lib.filterAttrs (name: _: config.flake.lib.nixos._isShareCommonHost name);

  # Operator documentation can query the evaluated host membership without
  # maintaining a second, time-sensitive host matrix. Return names only so the
  # query does not force package derivations.
  inventory =
    nixosConfigurations:
    lib.mapAttrs (
      hostName: nixos:
      let
        hostConfig = nixos.config;
      in
      {
        hostPackages = lib.filter (appEnabled hostConfig) hostPackageNames;
        optionPackages = lib.attrNames (
          lib.filterAttrs (_: entry: entry.installed { inherit hostName hostConfig; }) hostOptionPackages
        );
      }
    ) (appHosts nixosConfigurations);

  # Built through the perSystem nixpkgs instance (devshell surface),
  # not enabled as host apps.
  perSystemPackageNames = [
    "restringer"
  ];
in
{
  flake.lib.nixos._cacheRootsInventory = inventory;

  perSystem =
    {
      pkgs,
      system,
      self',
      inputs',
      ...
    }:
    let
      # Only hosts this system can build for. A host on another platform
      # belongs to that platform's cache-roots, not this one.
      hosts = lib.filterAttrs (_: nixos: nixos.pkgs.stdenv.hostPlatform.system == system) (
        appHosts config.flake.nixosConfigurations
      );

      hostEntries =
        hostName: nixos:
        let
          hostConfig = nixos.config;
        in
        map (name: {
          key = "${hostName}/${name}";
          pkgName = name;
          path = hostConfig.programs.${name}.extended.package;
        }) (lib.filter (appEnabled hostConfig) hostPackageNames)
        ++
          lib.mapAttrsToList
            (name: entry: {
              key = "${hostName}/${name}";
              pkgName = name;
              path = entry.path {
                inherit hostConfig;
                hostPkgs = nixos.pkgs;
              };
            })
            (lib.filterAttrs (_: entry: entry.installed { inherit hostName hostConfig; }) hostOptionPackages);

      hostConfigs = lib.mapAttrsToList (hostName: nixos: {
        inherit hostName;
        hostConfig = nixos.config;
      }) hosts;

      # A name no host enables publishes nothing, so the list would carry it
      # forever while the cache stayed unchanged. That is the failure mode
      # this whole file exists to prevent, so it aborts rather than thins the
      # output silently. Renaming an app or turning it off on the last host
      # that had it lands here.
      unusedAppNames = lib.filter (
        name: !(lib.any ({ hostConfig, ... }: appEnabled hostConfig name) hostConfigs)
      ) hostPackageNames;

      # cacheRoots.nvidiaKernelModules = false on every NVIDIA host is a policy
      # opt-out, not a dead name: neither remedy the throw below offers applies
      # to it. A fleet with no NVIDIA host still reports the entry as unused.
      policyExcludedNames = lib.optional (lib.any (
        { hostConfig, ... }: nvidiaLoaded hostConfig
      ) hostConfigs) "nvidia-kernel-modules";

      unusedOptionNames = lib.subtractLists policyExcludedNames (
        lib.attrNames (
          lib.filterAttrs (
            _: entry:
            !(lib.any ({ hostName, hostConfig }: entry.installed { inherit hostName hostConfig; }) hostConfigs)
          ) hostOptionPackages
        )
      );

      unused = unusedAppNames ++ unusedOptionNames;

      entries =
        if unused != [ ] then
          throw "cache-roots: ${lib.concatStringsSep ", " unused} is listed in cache-roots.nix but enabled on no host that builds for ${system}; publishing it is a no-op. Drop the name or enable the app."
        else
          lib.concatLists (lib.mapAttrsToList hostEntries hosts)
          ++ map (name: {
            key = name;
            pkgName = name;
            path = self'.packages.${name};
          }) perSystemPackageNames
          ++ [
            # modules/agents/mcp.nix resolves MCP server packages from the
            # mcp-servers-nix input; host package sets carry a same-named but
            # different context7-mcp derivation no consumer runs.
            {
              key = "context7-mcp";
              pkgName = "context7-mcp";
              path = inputs'.mcp-servers-nix.packages.context7-mcp;
            }
            # modules/agents/antigravity-cli resolves the gfs patcher from the
            # gravityfalls input directly (both host builds and the
            # antigravity-cli/binary-patches CI check).
            {
              key = "gfs";
              pkgName = "gfs";
              path = inputs'.gravityfalls.packages.default;
            }
          ];

      # A glob in scripts/cache-coverage-allowlist.txt accepts a permanent local
      # build; a name here publishes the package instead. Holding both leaves a
      # glob that matches nothing, which then silently absorbs the next real
      # divergence on that name at --max-count 0. Names are read back off
      # `entries` so the guard cannot fall behind the linkFarm. The failure is a
      # throw rather than a failing runCommand so that
      # `nix flake check --no-build` still catches it.
      #
      # Matched on the derivation name and pname, which is what
      # scripts/cache-coverage.sh matches globs against: the entry name is
      # hand-chosen and carries no version, so it alone would miss
      # `proton-vpn-[0-9]*` against a versioned `proton-vpn` derivation, and
      # version-anchored globs are already the file's convention for wrapper
      # entries. The entry name is checked too. The detector never sees it, so a
      # glob spelled that way suppresses nothing, but it states the same
      # disposition this rule forbids, and it is the one candidate guaranteed to
      # exist when a path exposes neither name nor pname. The host-qualified
      # linkFarm key is not checked, because no glob is written that way.
      #
      # The domain is the entries, not the closure members cache-push also
      # serves: that closure does not exist at evaluation time. A glob written
      # against a closure member (nemo-[0-9]* under nemo-with-extensions) still
      # passes here; https://github.com/Bad3r/nixos/issues/428 covers it from CI.
      allowlistGlobs =
        let
          globOf =
            line:
            let
              m = builtins.match "[[:space:]]*([^#[:space:]]+).*" line;
            in
            if m == null then null else lib.head m;
          globs = lib.filter (glob: glob != null) (
            map globOf (lib.splitString "\n" (builtins.readFile ../../scripts/cache-coverage-allowlist.txt))
          );
        in
        # This is a second parser of a format whose only other reader is
        # scripts/cache-coverage.sh. A format change this regex stops matching
        # would empty the glob list and turn the guard green rather than red,
        # so an empty parse is the failure, not a pass.
        if globs == [ ] then
          throw "cache-roots: parsed no globs out of scripts/cache-coverage-allowlist.txt; the disjointness guard would pass vacuously"
        else
          globs;

      globMatches =
        name: glob:
        builtins.match (builtins.replaceStrings [ "." "+" "*" "?" ] [ "\\." "\\+" ".*" "." ] glob) name
        != null;

      allowlistedPublished = lib.filter (
        entry:
        lib.any (candidate: lib.any (globMatches candidate) allowlistGlobs) (
          [ entry.pkgName ]
          ++ lib.optional (entry.path ? name) entry.path.name
          ++ lib.optional (entry.path ? pname) entry.path.pname
        )
      ) entries;

      # Hosts share most apps, so the same derivation arrives under several
      # host-qualified keys. linkFarm rejects duplicate keys, not duplicate
      # paths, and the keys already differ; the closure counts each path once.
      #
      # Every output is linked, not just the default one. cache-push walks the
      # closure of this linkFarm, and a multi-output derivation's outPath does
      # not reach its siblings, so those outputs would be built on CI and then
      # dropped. nvidia-x11 alone splits into out, lib32, bin, modsrc, and
      # firmware.
      linkFarmEntries = lib.concatMap (
        entry:
        map (output: {
          name = "${entry.key}/${output}";
          path = entry.path.${output};
        }) (entry.path.outputs or [ "out" ])
      ) entries;

      buildsHere = hosts != { };

      # Computed once per host and shared with nvidiaCachePolicyFailures below,
      # which would otherwise re-evaluate the same policy a second time per host.
      nvidiaPolicyByHost = lib.mapAttrs (
        hostName: nixos: nvidiaKernelModulesCachePolicyFor hostName nixos.config
      ) hosts;

      # Force every registered host policy before testing the published-entry
      # contract. Otherwise a non-NVIDIA host's unknown cacheRoots key could
      # remain lazy forever and a future GPU enablement would be fail-open.
      nvidiaCachePolicyValidation = builtins.deepSeq (lib.attrValues nvidiaPolicyByHost) true;

      # A false host policy may exclude only the kernel-module entry. Compare
      # the publisher's actual entries with the evaluated retained userspace
      # policy, so an intentional nvidiaSettings=false override stays valid.
      nvidiaCachePolicyFailures =
        let
          publishedFor =
            hostName:
            map (entry: entry.pkgName) (
              lib.filter (entry: entry.key == "${hostName}/${entry.pkgName}") entries
            );
          excluded = lib.filterAttrs (
            hostName: nixos:
            let
              policy = nvidiaPolicyByHost.${hostName};
            in
            builtins.seq policy (nvidiaLoaded nixos.config && !policy)
          ) hosts;
          # Derived from hostOptionPackages' own installed predicates rather than
          # hand-listed, so a future NVIDIA-adjacent entry stays covered by this
          # check instead of silently falling outside it.
          retainedFor =
            hostName: hostConfig:
            lib.attrNames (
              lib.filterAttrs (
                name: entry:
                name != "nvidia-kernel-modules"
                && lib.hasPrefix "nvidia-" name
                && entry.installed { inherit hostName hostConfig; }
              ) hostOptionPackages
            );
        in
        lib.concatLists (
          lib.mapAttrsToList (
            hostName: nixos:
            let
              names = publishedFor hostName;
            in
            lib.optional (lib.elem "nvidia-kernel-modules" names) "${hostName}: nvidia-kernel-modules must remain outside the published cache roots"
            ++ map (name: "${hostName}: cache policy dropped retained NVIDIA entry ${name}") (
              lib.subtractLists names (retainedFor hostName nixos.config)
            )
          ) excluded
        );

      formatCaseFailures =
        config.flake.lib.nixos._formatCheckFailures
          or (throw "modules/lib/check-failures.nix no longer exports flake.lib.nixos._formatCheckFailures");

      nvidiaCachePolicyCheck =
        if nvidiaKernelModulesPolicyTestFailures != [ ] then
          throw (
            formatCaseFailures "cache-roots" (
              map (
                test: "nvidia kernel modules cache policy fixture failed: ${test.name}"
              ) nvidiaKernelModulesPolicyTestFailures
            )
          )
        else if !nvidiaCachePolicyValidation then
          throw (
            formatCaseFailures "cache-roots" [
              "nvidia kernel modules cache policy validation did not evaluate to true"
            ]
          )
        else if nvidiaCachePolicyFailures != [ ] then
          throw (formatCaseFailures "cache-roots" nvidiaCachePolicyFailures)
        else
          pkgs.runCommandLocal "cache-roots-nvidia-cache-policy" { } "touch $out";
    in
    {
      packages = lib.mkIf buildsHere {
        cache-roots = pkgs.linkFarm "cache-roots" linkFarmEntries;
      };

      # Gated with packages above: the guard reads each entry's derivation, so
      # it belongs on the system that publishes them rather than resolving every
      # host's package set under every other perSystem instance.
      checks = lib.mkIf buildsHere {
        cache-roots-allowlist-disjoint =
          if allowlistedPublished == [ ] then
            pkgs.runCommand "cache-roots-allowlist-disjoint" { } "touch $out"
          else
            throw "cache-roots: ${
              lib.concatMapStringsSep ", " (entry: entry.pkgName) allowlistedPublished
            } is published by cache-roots.nix and also matched by a glob in scripts/cache-coverage-allowlist.txt; allowlisting and caching are mutually exclusive dispositions. Delete the glob (docs/reference/cache-coverage.md).";
        cache-roots-nvidia-cache-policy = nvidiaCachePolicyCheck;
      };
    };
}
