{ config, lib, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      renderWrapper =
        { installMethods }:
        import ./_launcher.nix {
          inherit
            lib
            pkgs
            installMethods
            ;
          inherit (config.flake.lib.agents) scratchDir;
          claudePkg = "/nix/store/test-claude";
          bunInstallDir = "/nix/store/test-bun";
          externalBinary = "/nix/store/test-external/bin/claude";
          launcherDir = "/home/test/.local/bin";
        };
      installMethodVariants = {
        bun = {
          bun.enable = true;
          nix.enable = false;
        };
        nix = {
          bun.enable = false;
          nix.enable = true;
        };
        external = {
          bun.enable = false;
          nix.enable = false;
        };
      };
      variants = lib.mapAttrs (
        _name: installMethods: renderWrapper { inherit installMethods; }
      ) installMethodVariants;
      wrapperPaths = lib.mapAttrs (_: wrapper: lib.getExe wrapper.claudeWrapped) variants;
      # Hand translations of the two consumer regexes, the only pieces of the
      # contract evaluated outside the build script below.
      targetLinePattern = ''^[[:space:]]*target=('/[^']+'|"/[^"]+"|/[^[:space:]#]+)[[:space:]]*$'';
      shebangLinePattern = ".*[/[:space:]](bash|dash|zsh|ksh|ash|sh)([[:space:]].*)?";
      # writeShellScriptBin prepends "#!${pkgs.runtimeShell}", so the shebang
      # the classifier sees is never part of wrapperBody.
      wrapperShebangLine = "#!${pkgs.runtimeShell}";
      # Every regex the build script recovers from shell-wrapper.patch. The
      # check below opts into CI's runtime build (passthru.runtimeCheck), so
      # the script does run there, but only on `nix build`; pinning each
      # literal here additionally fails eval, catching a patch-side drift in
      # `nix flake check --no-build` without waiting on a full build.
      patchRegexLiterals = {
        shebang = ''/(?:^|[/\s])(?:bash|dash|zsh|ksh|ash|sh)(?:\s|$)/'';
        target = ''/^\s*target=(?:"([^"]+)"|'([^']+)'|([^\s#]+))\s*$/m'';
        exec = ''/^\s*exec\s+(?:-a\s+(?:"[^"]*"|'[^']*'|\S+)\s+)?(["'])(\/[^"'\n]*\/\.[^"'\n/]+-wrapped_*)\1/m'';
      };
      shellWrapperPatchText = builtins.readFile ../../../packages/tweakcc/shell-wrapper.patch;
      driftedPatchRegexes = lib.attrNames (
        lib.filterAttrs (_name: literal: !(lib.hasInfix literal shellWrapperPatchText)) patchRegexLiterals
      );
      wrapperTargetCounts = lib.mapAttrs (
        _name: wrapper:
        lib.count (line: builtins.match targetLinePattern line != null) (
          lib.splitString "\n" wrapper.wrapperBody
        )
      ) variants;
    in
    {
      checks = {
        "claude-code/wrapper-target-contract" =
          assert lib.assertMsg (driftedPatchRegexes == [ ])
            "packages/tweakcc/shell-wrapper.patch changed its ${lib.concatStringsSep ", " driftedPatchRegexes} regex; re-run the claude-code/wrapper-target-contract build and update modules/agents/claude-code/checks.nix";
          assert lib.assertMsg (builtins.match shebangLinePattern wrapperShebangLine != null)
            "claude-code wrapper shebang ${wrapperShebangLine} is not classified as a shell launcher by packages/tweakcc/shell-wrapper.patch, so the target= resolver is never reached";
          assert lib.assertMsg (lib.all (count: count == 1) (lib.attrValues wrapperTargetCounts))
            "claude-code wrapper lost its single standalone absolute target assignment consumed by packages/tweakcc/shell-wrapper.patch";
          pkgs.runCommandLocal "claude-code-wrapper-target-contract"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.makeWrapper ];
            }
            ''
              mkdir -p probe/bin
              # Reproduce wrapping an existing shell launcher beside its hidden
              # binary, which creates both shell hops and the collision suffix.
              install -m 0755 ${lib.getExe pkgs.hello} probe/bin/.hello-wrapped
              makeShellWrapper "$PWD/probe/bin/.hello-wrapped" "$PWD/probe/bin/hello" \
                --inherit-argv0 --set CLAUDE_CODE_WRAPPER_PROBE 1
              wrapProgram "$PWD/probe/bin/hello" --set CLAUDE_CODE_WRAPPER_PROBE 1
              PROBE_OUTER="$PWD/probe/bin/hello"
              PROBE_INNER="$PWD/probe/bin/.hello-wrapped_"
              PROBE_TARGET="$PWD/probe/bin/.hello-wrapped"
              makeShellWrapper "$PROBE_TARGET" "$PWD/probe/bin/no-argv0" \
                --set CLAUDE_CODE_WRAPPER_PROBE 1
              for probeFile in "$PROBE_OUTER" "$PROBE_INNER" "$PWD/probe/bin/no-argv0"; do
                if [ ! -f "$probeFile" ]; then
                  echo "makeWrapper did not create $probeFile" >&2
                  exit 1
                fi
              done
              makeWrapper ${lib.getExe pkgs.hello} "$PWD/probe/bin/interpreter" \
                --add-flags "$PWD/probe/bin/cli.js"
              PATCH_FILE=${../../../packages/tweakcc/shell-wrapper.patch} \
                PROBE_FILE="$PROBE_OUTER" \
                PROBE_WRAPPED="$PROBE_INNER" \
                PROBE_INNER="$PROBE_INNER" \
                PROBE_TARGET="$PROBE_TARGET" \
                PROBE_NO_ARG="$PWD/probe/bin/no-argv0" \
                PROBE_INTERPRETER="$PWD/probe/bin/interpreter" \
                ${lib.getExe pkgs.nodejs} --input-type=module <<'NODE'
              import { readFileSync } from "node:fs";

              const patch = readFileSync(process.env.PATCH_FILE, "utf8");
              const wrapperPaths = ${builtins.toJSON wrapperPaths};
              const regexLiterals = patch
                .split("\n")
                .flatMap((line) => {
                  const match =
                    line.match(/^\+\s+(\/.*\/[a-z]*)$/) ??
                    line.match(/^\+\s+if \((\/.*\/[a-z]*)\.test\(/);
                  return match ? [match[1]] : [];
                });
              const regexFromLiteral = (literal) => {
                const closingSlash = literal.lastIndexOf("/");
                return new RegExp(
                  literal.slice(1, closingSlash),
                  literal.slice(closingSlash + 1)
                );
              };
              const regexes = regexLiterals.map(regexFromLiteral);
              const pick = (label, needle) => {
                const found = regexes.filter((regex) => regex.source.includes(needle));
                if (found.length !== 1) {
                  throw new Error(
                    "shell-wrapper.patch must expose exactly one " +
                      label +
                      " regex, found " +
                      found.length
                  );
                }
                return found[0];
              };
              const shebangPattern = pick("shebang", "bash|dash");
              const targetPattern = pick("target", "target=");
              const execPattern = pick("exec", "exec");
              for (const [name, path] of Object.entries(wrapperPaths)) {
                const wrapper = readFileSync(path, "utf8");
                if (!shebangPattern.test(wrapper.split("\n")[0])) {
                  throw new Error(
                    "claude-code " +
                      name +
                      " wrapper shebang is not classified as a shell launcher"
                  );
                }
                const matches = wrapper.split("\n").flatMap((line) => {
                  const match = line.match(targetPattern);
                  return match ? [match[1] ?? match[2] ?? match[3]] : [];
                });
                if (matches.length !== 1) {
                  throw new Error(
                    "claude-code " +
                      name +
                      " wrapper must have exactly one target assignment, found " +
                      matches.length
                  );
                }
                if (!matches[0].startsWith("/")) {
                  throw new Error(
                    "claude-code " + name + " wrapper target is not absolute: " + matches[0]
                  );
                }
              }
              const probe = readFileSync(process.env.PROBE_FILE, "utf8");
              if (!shebangPattern.test(probe.split("\n")[0])) {
                throw new Error(
                    "makeWrapper no longer emits a shebang classified as a shell launcher"
                );
              }
              const execMatch = probe.match(execPattern);
              if (!execMatch) {
                throw new Error(
                  "makeWrapper no longer emits the exec form consumed by shell-wrapper.patch"
                );
              }
              if (execMatch[2] !== process.env.PROBE_WRAPPED) {
                throw new Error(
                  "makeWrapper exec target capture is " +
                    execMatch[2] +
                    ", expected " +
                    process.env.PROBE_WRAPPED
                );
              }
              const innerProbe = readFileSync(process.env.PROBE_INNER, "utf8");
              if (!shebangPattern.test(innerProbe.split("\n")[0])) {
                throw new Error(
                  "makeWrapper --inherit-argv0 no longer emits a shell-classified wrapper"
                );
              }
              const innerMatch = innerProbe.match(execPattern);
              if (!innerMatch || innerMatch[2] !== process.env.PROBE_TARGET) {
                throw new Error(
                  "makeWrapper --inherit-argv0 exec form is not consumed by shell-wrapper.patch"
                );
              }
              const noArgProbe = readFileSync(process.env.PROBE_NO_ARG, "utf8");
              const noArgMatch = noArgProbe.match(execPattern);
              if (!noArgMatch || noArgMatch[2] !== process.env.PROBE_TARGET) {
                throw new Error(
                  "makeShellWrapper no-argv0 exec form is not consumed by shell-wrapper.patch"
                );
              }
              if (/\bexec\s+-a\b/.test(noArgProbe)) {
                throw new Error("makeShellWrapper no-argv0 probe unexpectedly sets argv0");
              }
              const interpreterProbe = readFileSync(process.env.PROBE_INTERPRETER, "utf8");
              if (execPattern.test(interpreterProbe)) {
                throw new Error(
                  "exec grammar resolves a generic makeWrapper interpreter wrapper"
                );
              }
              NODE
              echo "ok: Claude wrapper and shell-wrapper.patch contracts" > $out
            '';

        "claude-code/launcher-env" =
          let
            nixWrapFlags = import ./_wrap-flags.nix { inherit lib; };
            probeText = ''
              printf 'TEAMMATE=%s\nNONESS=%s\nTELEM=%s\nOBSERVER=%s\nCODEMODE=%s\nARGS=%s\n' \
                "''${CLAUDE_CODE_TEAMMATE_COMMAND-<unset>}" \
                "''${CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC-<unset>}" \
                "''${DISABLE_TELEMETRY-<unset>}" \
                "''${CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS-<unset>}" \
                "''${CLAUDE_CODE_EXPERIMENTAL_CODE_MODE-<unset>}" \
                "$*"
            '';
            probeTarget = pkgs.writeShellScript "claude-env-probe" probeText;
            probePackage = pkgs.writeShellScriptBin "claude" probeText;
            # Stands in for the Nix-wrapped package with nixos.nix's real wrapProgram flags.
            probePackageWrapped =
              pkgs.runCommandLocal "claude-env-probe-wrapped" { nativeBuildInputs = [ pkgs.makeWrapper ]; }
                ''
                  mkdir -p "$out/bin"
                  cp ${lib.getExe probePackage} "$out/bin/claude"
                  chmod 0755 "$out/bin/claude"
                  wrapProgram "$out/bin/claude" ${nixWrapFlags.setFlags}
                '';
            nixWrappedLauncher = import ./_launcher.nix {
              inherit lib pkgs;
              installMethods = installMethodVariants.nix;
              claudePkg = "${probePackageWrapped}";
              bunInstallDir = "/nix/store/test-bun";
              externalBinary = "/nix/store/test-external/bin/claude";
              scratchDir = "./scratch";
              launcherDir = "/home/test/.local/bin";
            };
            launcher = import ./_launcher.nix {
              inherit lib pkgs;
              installMethods = installMethodVariants.external;
              claudePkg = "/nix/store/test-claude";
              bunInstallDir = "/nix/store/test-bun";
              externalBinary = "${probeTarget}";
              scratchDir = "./scratch";
              launcherDir = "/home/test/.local/bin";
            };
          in
          pkgs.runCommandLocal "claude-code-launcher-env-check" { passthru.runtimeCheck = true; } ''
            set -euo pipefail
            claudeBin=${lib.getExe launcher.claudeWrapped}
            nixWrappedClaudeBin=${lib.getExe nixWrappedLauncher.claudeWrapped}
            bareNixWrappedBin=${lib.getExe' probePackageWrapped "claude"}
            assert_env() {
              local label=$1 expected=$2 actual=$3
              if [ "$actual" != "$expected" ]; then
                printf 'FAIL (%s):\nexpected:\n%s\ngot:\n%s\n' "$label" "$expected" "$actual" >&2
                exit 1
              fi
            }

            # Telemetry stays off without the variable that blocks Remote Control.
            got=$(env -i PATH="$PATH" "$claudeBin")
            assert_env "fresh claude" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

            # Explicit empty CLAUDE_CODE_TEAMMATE_COMMAND is replaced.
            got=$(env -i PATH="$PATH" CLAUDE_CODE_TEAMMATE_COMMAND="" "$claudeBin")
            assert_env "empty teammate claude" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

            # Manual override is preserved.
            got=$(env -i PATH="$PATH" CLAUDE_CODE_TEAMMATE_COMMAND=/custom/bin/claude "$claudeBin")
            assert_env "custom override claude" $'TEAMMATE=/custom/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

            # The Nix-wrapped package behind the launcher.
            got=$(env -i PATH="$PATH" "$nixWrappedClaudeBin")
            assert_env "nix wrapped claude" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

            # Per-session observer flags and callerOverridable env overrides.
            got=$(env -i PATH="$PATH" "$claudeBin" --no-observer -p hi)
            assert_env "claude --no-observer" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=true\nARGS=-p hi' "$got"
            got=$(env -i PATH="$PATH" "$nixWrappedClaudeBin" --no-observer -p hi)
            assert_env "nix wrapped claude --no-observer" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=true\nARGS=-p hi' "$got"

            got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 "$claudeBin" --observer)
            assert_env "claude --observer overrides env" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=' "$got"

            got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0 "$claudeBin")
            assert_env "callerOverridable external" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=0\nARGS=' "$got"
            got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0 "$nixWrappedClaudeBin")
            assert_env "callerOverridable nix wrapped" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=0\nARGS=' "$got"
            got=$(env -i PATH="$PATH" CLAUDE_CODE_EXPERIMENTAL_OBSERVER_AGENTS=0 CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0 "$bareNixWrappedBin")
            assert_env "callerOverridable bare nix wrapped" $'TEAMMATE=<unset>\nNONESS=<unset>\nTELEM=1\nOBSERVER=0\nCODEMODE=0\nARGS=' "$got"

            # With only settings.json's env, the shell still gets a session TMPDIR and,
            # after Claude restores a PATH without the shim, the rm function.
            got=$(env -i PATH="$PATH" CLAUDE_CODE_SESSION_ID=0123abcd \
              TMPDIR=${launcher.sessionEnv.TMPDIR} \
              ${launcher.sessionEnv.CLAUDE_CODE_SHELL} -c -l 'PATH=${pkgs.coreutils}/bin; printf "%s %s" "$TMPDIR" "$(type -t rm)"')
            assert_env "settings env" "./scratch/sessions/0123abcd function" "$got"
            [ -d ./scratch/sessions/0123abcd ]

            # Without a session ID nothing creates the root, so the shell falls back.
            got=$(env -i PATH="$PATH" TMPDIR=./unmounted ${launcher.sessionEnv.CLAUDE_CODE_SHELL} -c -l 'echo "$TMPDIR"')
            assert_env "missing scratch root" /tmp "$got"

            # Flag parsing stops at the first non-matching argument.
            got=$(env -i PATH="$PATH" "$claudeBin" -- --no-observer)
            assert_env "claude stops after --" $'TEAMMATE=/home/test/.local/bin/claude\nNONESS=<unset>\nTELEM=1\nOBSERVER=1\nCODEMODE=true\nARGS=-- --no-observer' "$got"

            echo "ok: claude-code launcher env contract" >"$out"
          '';

        "claude-code/notify" =
          let
            inherit (config.flake.lib.agents._internal.hooks.raw.claude-notify.package pkgs) filter;
          in
          pkgs.runCommandLocal "claude-code-notify-check"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            ''
              check() {
                got=$(jq -r -f ${filter} <<<"$1")
                if [ "$got" != "$2" ]; then
                  printf 'FAIL: expected %s, got %s\n' "$2" "$got" >&2
                  exit 1
                fi
              }
              check '{"notification_type":"idle_prompt","cwd":"/w/r"}' \
                "summary='Claude Code · r' body='idle_prompt'"
              # notify-send decodes backslash escapes in the body.
              check '{"message":"C:\\new \\074b\\076 <i>"}' \
                "summary='Claude Code' body='C:\\\\new \\\\074b\\\\076 &lt;i&gt;'"
              touch "$out"
            '';

        # Runs the real claude-code-merge-flags against a fake HOME.
        "claude-code/flag-merge" =
          let
            inherit (import ./_flag-cache.nix { inherit lib pkgs; }) mergeFlags refreshFlags;
            serve =
              name: flags:
              pkgs.writeText name (
                builtins.toJSON { features = lib.mapAttrs (_: value: { inherit value; }) flags; }
              );
            first = serve "first.json" {
              account = false;
              config.limit = 1;
              flaky = true;
              fresh = true;
            };
            second = serve "second.json" {
              account = false;
              config.limit = 2;
              fresh = false;
              nullable = null;
            };
            live = pkgs.writeText "live.json" (
              builtins.toJSON {
                cachedGrowthBookFeatures = {
                  account = true;
                  config.limit = 1;
                  flaky = false;
                  localOnly = "x";
                };
                numStartups = 7;
              }
            );
          in
          pkgs.runCommandLocal "claude-code-flag-merge"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            ''
              merge() { ${lib.getExe mergeFlags} "$1"; }
              check() {
                local actual
                actual=$(jq -cS "$1" "$HOME/.claude.json")
                if [ "$actual" != "$2" ]; then
                  echo "FAIL: $1: expected $2, got $actual" >&2
                  exit 1
                fi
              }

              export HOME=$PWD/live
              mkdir -p "$HOME"
              install -m 600 ${live} "$HOME/.claude.json"

              # The first refresh adds flags and overrides none.
              merge ${first}
              check .cachedGrowthBookFeatures '{"account":true,"config":{"limit":1},"flaky":false,"fresh":true,"localOnly":"x"}'
              check .numStartups 7
              check '.cachedFeatureFlags == .cachedGrowthBookFeatures' true
              check '.cachedFeatureFlagsAt == .cachedGrowthBookFeaturesAt' true

              # Later refreshes apply upstream changes, and keep the account value
              # of a flag whose anonymous value did not move or was not served.
              merge ${second}
              check .cachedGrowthBookFeatures '{"account":true,"config":{"limit":2},"flaky":false,"fresh":false,"localOnly":"x","nullable":null}'
              [ "$(stat -c %a "$HOME/.claude.json")" = 600 ]

              # A flag served again after an omission keeps its account value too.
              merge ${first}
              check .cachedGrowthBookFeatures '{"account":true,"config":{"limit":1},"flaky":false,"fresh":true,"localOnly":"x","nullable":null}'

              # Empty and non-flag answers leave both files alone.
              cp "$HOME/.claude.json" before.json
              cp "$HOME/.claude/.nix-flag-base.json" before-base.json
              echo '{"features":{}}' >empty.json
              echo '<html>' >html.json
              for bad in empty html; do
                if merge "$bad.json" 2>/dev/null; then
                  echo "FAIL: accepted $bad.json" >&2
                  exit 1
                fi
                cmp before.json "$HOME/.claude.json"
                cmp before-base.json "$HOME/.claude/.nix-flag-base.json"
              done

              # A base record that is not a single JSON object leaves both files alone.
              for bad in '{}{}' '[]' '{'; do
                printf '%s' "$bad" >"$HOME/.claude/.nix-flag-base.json"
                cp "$HOME/.claude/.nix-flag-base.json" bad-base.json
                if merge ${first} 2>bad-base.err; then
                  echo "FAIL: accepted bad base record: $bad" >&2
                  exit 1
                fi
                grep -qF 'fix it, or delete it to reseed' bad-base.err
                cmp before.json "$HOME/.claude.json"
                cmp bad-base.json "$HOME/.claude/.nix-flag-base.json"
              done
              cp before-base.json "$HOME/.claude/.nix-flag-base.json"

              # A machine without a cache takes the served flags as they are.
              export HOME=$PWD/fresh
              mkdir -p "$HOME"
              merge ${first}
              check .cachedGrowthBookFeatures '{"account":false,"config":{"limit":1},"flaky":true,"fresh":true}'

              # A native binary that no longer reads the cache switch is refused
              # before any request.
              printf '\177ELF' >old-claude
              if ${lib.getExe refreshFlags} ./old-claude 2>refresh.err; then
                echo "FAIL: refresh accepted a binary without the cache switch" >&2
                exit 1
              fi
              grep -qF 'no longer reads CLAUDE_CODE_GB_DISK_CACHE_WHEN_TELEMETRY_OFF' refresh.err
              touch $out
            '';

        "claude-code/repl-wall-clock" =
          let
            inherit
              (import ./_activation.nix {
                inherit lib pkgs;
                osConfig = { };
                config.xdg.dataHome = "/var/empty";
                claudeSettingsFile = null;
                claudeJsonConfigFile = null;
                stateFile = null;
              })
              replWallClockPatch
              ;
            # A program that carries the initializers as 2.1.358 compiles them.
            source = pkgs.writeText "claude.c" ''
              #ifndef WALL_CLOCK
              #define WALL_CLOCK 30000
              #endif
              #ifndef MAX_TIMEOUT
              #define MAX_TIMEOUT 600000
              #endif
              #ifndef COPIES
              #define COPIES 1
              #endif
              #ifndef NEIGHBOURS
              #define NEIGHBOURS 0
              #endif
              #ifndef STATUS
              #define STATUS 0
              #endif
              #define TEXT_(x) #x
              #define TEXT(x) TEXT_(x)

              __asm__(".section .rodata\n"
                      ".balign 8\n"
                      "maxTimeout: .quad 0xfffe000000000000 + " TEXT(MAX_TIMEOUT) "\n"
                      "next: .quad 0\n"
                      ".text\n"
                      ".rept " TEXT(NEIGHBOURS) "\n"
                      "mov next(%rip), %rax\n"
                      "mov %rax, -0x2c4338(%r13)\n"
                      "movq $5, -0x285fd0(%r13)\n"
                      ".endr\n"
                      ".rept " TEXT(COPIES) "\n"
                      "mov maxTimeout(%rip), %rax\n"
                      "mov %rax, -0x2c4328(%r13)\n"
                      "movq $" TEXT(WALL_CLOCK) ", -0x285fc0(%r13)\n"
                      "mov next(%rip), %rax\n"
                      "mov %rax, -0x2c4358(%r13)\n"
                      ".endr\n");

              int main(void) { return STATUS; }
            '';
          in
          pkgs.runCommandCC "claude-code-repl-wall-clock-check" { passthru.runtimeCheck = true; } ''
            patch() { ${lib.getExe replWallClockPatch} "$1"; }

            # binary NAME DEFINE...
            binary() {
              local name=$1
              shift
              $CC -Wl,--build-id=none "$@" ${source} -o "$name"
            }

            binary claude
            binary expected -DWALL_CLOCK=60000
            patch claude
            cmp claude expected
            [ -x claude ]

            # A second switch finds the patch in place and rewrites nothing.
            inode=$(stat -c %i claude)
            patch claude
            [ "$(stat -c %i claude)" = "$inode" ]

            # A binary patched to another limit takes the new one.
            binary retuned -DWALL_CLOCK=45000
            patch retuned
            cmp retuned expected

            # Another constant and immediate directly before the pair do not hide it.
            binary neighbour -DNEIGHBOURS=1
            binary neighbour-expected -DNEIGHBOURS=1 -DWALL_CLOCK=60000
            patch neighbour
            cmp neighbour neighbour-expected

            # refused NAME: the patch fails and leaves the binary alone.
            refused() {
              cp "$1" before
              if patch "$1"; then
                echo "FAIL: $1 was accepted" >&2
                exit 1
              fi
              cmp "$1" before
            }

            # Another maximum, an ambiguous match, and a copy that does not start.
            binary other-limit -DMAX_TIMEOUT=500000
            refused other-limit
            binary double -DCOPIES=2
            refused double
            binary broken -DSTATUS=1
            refused broken
            printf '#!%s\n' ${pkgs.runtimeShell} >script
            chmod 755 script
            refused script
            [ -z "$(find . -name '*.repl-wall-clock-*')" ]
            touch $out
          '';

        "claude-code/telemetry-gates" =
          let
            inherit
              (import ./_activation.nix {
                inherit lib pkgs;
                osConfig = { };
                config.xdg.dataHome = "/var/empty";
                claudeSettingsFile = null;
                claudeJsonConfigFile = null;
                stateFile = null;
              })
              telemetryGatesPatch
              ;
          in
          pkgs.runCommandLocal "claude-code-telemetry-gates-check" { passthru.runtimeCheck = true; } ''
            patch() { ${lib.getExe telemetryGatesPatch} "$1"; }

            # Every gate as 2.1.357 compiles it: the code before the changed bytes,
            # those bytes stock and patched, and the code after them.
            # code-review eval run
            eval=('\x55\xe8\x94\xdc\xf1\xfa\x85\xc0\x0f\x84\x89\x00\x00\x00' '\x49\x8b' '\xeb\x59' '\xb5\x68\xb2\xd5\xff\x48\x89\x34\x24\xe8\xea\xb8\x7b\xfa\x49\x85\x45\x68\x75\x4b\x81\x78\x0c\xaf\xb9\xff\xff\x75\x42\x41\xf6\x85\xbd\xfe\xd9\xff\x01\x75\x38\x48\x89\xc7\x41\x8d\x4e\x0a\x41\x8d\x56\x06\x48\x8b\x34\x24\x49\x89\xc8\xe8\x92\x65\x7c\xfa\xbf\xfc\x9d\x73\x01\xe8\xbc\x5f\x34\xfa\x49\xba\x70\x61\x79\x6c\x6c\x6f\x61\x64\xe8\xbf\x2d\x3a\xfa\x75\x2e\x41\x8d\x46\x01\xeb\x2a')
            # saved flags in blocking gates
            saved=('\xe8\xf4\x99\x7a\xfd\xe8\x28\x7a\x71\xfd' '\x75\x5d' '\xeb\x5d' '\x48\x85\xdb\x74\xc8\x49\x85\x5d\x68\x75\xc2\x8b\x43\x0c\x0d\x00\x00\x80\x00\x3d\xaf\xb9\xff\xff\x75\xb8\x48\x63\xc0\x49\x8d\x8d\x84\x1f\x14\x00\x48\x8d\x0c\x81\x8b\x09\x4d\x8b\xa5\x68\x18\x00\x00\x49\x01\xcc\x4c\x89\xfe\x48\x89\xdf\x41\xff\xd4\x48\x83\xf8\x07\x0f\x94\xc0')
            # Remote Control
            remote=('\xe8\x5e\x7a\x03\xfc\xe8\xb9\xd0\xb3\xfb' '\x0f\x85' '\x90\xe9' '\xbc\x00\x00\x00\xe8\x2e\xe9\x6b\xfe\x48\x83\xf8\x02\x75\x05\xe8\xf1\xa2\xfa\xfb\x48\x83\xf8\x0a\x76\x67\x49\x39\x45\xf8\x74\x61')
            # remote-control --only-plugins
            plugins=('\x48\x8b\x7d\x98\xe8\xc3\x65\xa3\xfe\x48\x8b\x7d\x98\xe8\x84\x00\xb1\xf7\x85\xc0' '\x74\x1c' '\xeb\x1c' '\xbf\x2a\xf4\x02\x00\xe8\x86\x08\x3a\xf7\x41\x8d\x76\x0a\xe8\xe5\xe8\xee\xf9\x48\x8b\x75\xe8\xe9')
            stock() { printf '%s' "$1$2$4"; }
            patched() { printf '%s' "$1$3$4"; }

            # binary NAME EXIT_STATUS CODE...: a script that carries gate bytes.
            binary() {
              local name=$1 status=$2
              shift 2
              printf '#!%s\nexit %s\n' ${pkgs.runtimeShell} "$status" >"$name"
              printf '%b' "$@" >>"$name"
              chmod 755 "$name"
            }

            all=("$(stock "''${eval[@]}")" "$(stock "''${saved[@]}")" "$(stock "''${remote[@]}")" "$(stock "''${plugins[@]}")")
            binary claude 0 "''${all[@]}"
            binary expected 0 "$(patched "''${eval[@]}")" "$(patched "''${saved[@]}")" \
              "$(patched "''${remote[@]}")" "$(patched "''${plugins[@]}")"
            patch claude
            cmp claude expected
            [ -x claude ]

            # A second switch finds the patches in place and rewrites nothing.
            inode=$(stat -c %i claude)
            patch claude
            [ "$(stat -c %i claude)" = "$inode" ]

            # fails CODE NAME EXPECTED: the patch exits CODE and leaves EXPECTED.
            fails() {
              local want=$1 name=$2 expected=$3 status=0
              patch "$name" || status=$?
              if [ "$status" -ne "$want" ]; then
                echo "FAIL: $name exited $status, expected $want" >&2
                exit 1
              fi
              cmp "$name" "$expected"
            }

            # A gate that is missing or ambiguous stays stock, the others are patched.
            binary missing 0 "''${all[@]:1}"
            binary missing-expected 0 "$(patched "''${saved[@]}")" "$(patched "''${remote[@]}")" "$(patched "''${plugins[@]}")"
            fails 4 missing missing-expected
            inode=$(stat -c %i missing)
            fails 4 missing missing-expected
            [ "$(stat -c %i missing)" = "$inode" ]
            binary double 0 "''${all[0]}" "''${all[@]}"
            binary double-expected 0 "''${all[0]}" "''${all[0]}" \
              "$(patched "''${saved[@]}")" "$(patched "''${remote[@]}")" "$(patched "''${plugins[@]}")"
            fails 4 double double-expected

            # No gate at all, or a copy that does not start, leaves the binary alone.
            binary none 0
            cp none none-expected
            fails 4 none none-expected
            binary broken 1 "''${all[@]}"
            cp broken broken-expected
            fails 1 broken broken-expected
            [ -z "$(find . -name '*.telemetry-gates-*')" ]
            touch $out
          '';

        # Runs the real claude-code-apply-config against a fake HOME. This opts
        # into .github/workflows/check.yml's "Run runtime check suites" step via
        # passthru.runtimeCheck; without it CI only forces the drvPath.
        "claude-code/activation-merge" =
          let
            inherit
              (import ./_activation.nix {
                inherit lib pkgs;
                osConfig = { };
                config.xdg.dataHome = "/var/empty";
                claudeSettingsFile = null;
                claudeJsonConfigFile = null;
                stateFile = null;
              })
              applyConfig
              ;
            json = name: value: pkgs.writeText name (builtins.toJSON value);
            settingsTemplate = json "settings-template.json" {
              enabledPlugins."kept@mkt" = true;
              model = "nix-model";
              permissions.allow = [ "Read(**)" ];
            };
            claudeJsonTemplate = json "claude-json-template.json" {
              mcpServers.ctx7 = {
                type = "http";
                url = "https://example.invalid/mcp";
              };
              theme = "dark";
            };
            stateTemplate = json "state-template.json" {
              version = 1;
              settings = [
                "enabledPlugins"
                "model"
                "permissions"
              ];
              claudeJson = [ "theme" ];
              mcpServers = [ "ctx7" ];
            };
            liveSettings = json "live-settings.json" {
              enabledPlugins = {
                "gone@mkt" = true;
                "kept@mkt" = false;
              };
              model = "user-model";
              permissions = {
                additionalDirectories = [ "/tmp" ];
                allow = [ "Bash(ls *)" ];
              };
              # Recorded by the previous switch, no longer declared.
              staleKey = true;
              # Written by Claude, never recorded.
              tui = "fullscreen";
            };
            liveClaudeJson = json "live-claude-json.json" {
              mcpServers = {
                ctx7 = {
                  command = "old";
                  args = [ "old" ];
                };
                mine.command = "keep-me";
                oldNix.command = "gone";
              };
              numStartups = 7;
              staleUi = "x";
              theme = "light";
            };
            previousState = json "previous-state.json" {
              version = 1;
              settings = [
                "enabledPlugins"
                "model"
                "permissions"
                "staleKey"
              ];
              claudeJson = [
                "staleUi"
                "theme"
              ];
              mcpServers = [
                "ctx7"
                "oldNix"
              ];
            };
          in
          pkgs.runCommandLocal "claude-code-activation-merge"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.jq ];
            }
            ''
              apply() {
                ${lib.getExe applyConfig} ${settingsTemplate} ${claudeJsonTemplate} ${stateTemplate}
              }
              check() {
                local file=$1 query=$2 expected=$3 actual
                actual=$(jq -cS "$query" "$file")
                if [ "$actual" != "$expected" ]; then
                  echo "FAIL: $file: $query: expected $expected, got $actual" >&2
                  exit 1
                fi
              }
              seed() {
                export HOME=$PWD/$1
                mkdir -p "$HOME/.claude"
              }
              put() {
                install -m 600 "$1" "$2"
              }

              # A record from the previous switch.
              seed recorded
              put ${liveSettings} "$HOME/.claude/settings.json"
              put ${liveClaudeJson} "$HOME/.claude.json"
              put ${previousState} "$HOME/.claude/.nix-managed.json"
              apply
              s=$HOME/.claude/settings.json
              c=$HOME/.claude.json
              check "$s" 'has("staleKey")' false
              check "$s" '.tui' '"fullscreen"'
              check "$s" '.model' '"nix-model"'
              check "$s" '.enabledPlugins' '{"kept@mkt":true}'
              check "$s" '.permissions' '{"allow":["Read(**)"]}'
              check "$c" 'has("staleUi")' false
              check "$c" '.numStartups' 7
              check "$c" '.theme' '"dark"'
              check "$c" '.mcpServers.ctx7' '{"type":"http","url":"https://example.invalid/mcp"}'
              check "$c" '.mcpServers | has("oldNix")' false
              check "$c" '.mcpServers.mine' '{"command":"keep-me"}'
              cmp ${stateTemplate} "$HOME/.claude/.nix-managed.json"

              # A second run changes nothing.
              cp "$s" settings.first
              cp "$c" claude-json.first
              apply
              cmp settings.first "$s"
              cmp claude-json.first "$c"

              # Without a record nothing is deleted, and the record is seeded.
              seed first-run
              put ${liveSettings} "$HOME/.claude/settings.json"
              put ${liveClaudeJson} "$HOME/.claude.json"
              apply
              check "$HOME/.claude/settings.json" 'has("staleKey")' true
              check "$HOME/.claude/settings.json" '.model' '"nix-model"'
              check "$HOME/.claude.json" '.mcpServers | has("oldNix")' true
              cmp ${stateTemplate} "$HOME/.claude/.nix-managed.json"

              # An empty settings.json and a missing ~/.claude.json read as {}.
              seed empty
              : >"$HOME/.claude/settings.json"
              apply
              check "$HOME/.claude/settings.json" '.model' '"nix-model"'
              check "$HOME/.claude.json" '.mcpServers.ctx7.type' '"http"'

              # A record that is not version 1 aborts before any file changes.
              n=0
              for record in 'not json' "" '{"version":2,"settings":[],"claudeJson":[],"mcpServers":[]}'; do
                n=$((n + 1))
                seed "corrupt-$n"
                put ${liveSettings} "$HOME/.claude/settings.json"
                printf '%s' "$record" >"$HOME/.claude/.nix-managed.json"
                if apply; then
                  echo "FAIL: record accepted: $record" >&2
                  exit 1
                fi
                cmp ${liveSettings} "$HOME/.claude/settings.json"
                [ ! -e "$HOME/.claude.json" ]
              done

              # A live file that is not one JSON object aborts and stays as is.
              seed not-object
              printf '[]' >"$HOME/.claude/settings.json"
              if apply; then
                echo "FAIL: array settings.json accepted" >&2
                exit 1
              fi
              [ "$(cat "$HOME/.claude/settings.json")" = "[]" ]

              # A bad ~/.claude.json aborts before settings.json or the state record changes.
              n=0
              for bad in '[]' '{"mcpServers":[]}'; do
                n=$((n + 1))
                seed "bad-claude-json-$n"
                put ${liveSettings} "$HOME/.claude/settings.json"
                put ${previousState} "$HOME/.claude/.nix-managed.json"
                printf '%s' "$bad" >"$HOME/.claude.json"
                if apply; then
                  echo "FAIL: bad ~/.claude.json accepted: $bad" >&2
                  exit 1
                fi
                cmp ${liveSettings} "$HOME/.claude/settings.json"
                cmp ${previousState} "$HOME/.claude/.nix-managed.json"
                [ "$(cat "$HOME/.claude.json")" = "$bad" ]
                [ -z "$(find "$HOME" -name '*.nix-??????')" ]
              done

              echo "ok: claude-code-apply-config contract" >$out
            '';

        "claude-code/websearch-check" =
          let
            plugin = builtins.path {
              path = ./marketplace/kagi-websearch;
              name = "claude-code-kagi-websearch";
            };
            websearchCheck = import ./_websearch-check.nix { inherit lib pkgs plugin; };
            registerSource = builtins.readFile "${plugin}/hooks/register.ts";
            literal =
              name: builtins.head (builtins.match ''.*const ${name} =[[:space:]]*"([^"]*)";.*'' registerSource);
            literals = map literal [
              "SYSTEM"
              "ASK"
              "ERROR_PREFIX"
            ];
          in
          pkgs.runCommandLocal "claude-code-websearch-check-test"
            {
              passthru.runtimeCheck = true;
              nativeBuildInputs = [ pkgs.makeWrapper ];
            }
            ''
              set -euo pipefail
              export HOME=$PWD/home
              export XDG_STATE_HOME=$PWD/state
              mkdir -p "$HOME" "$XDG_STATE_HOME/kagi-search"
              report="$XDG_STATE_HOME/kagi-search/claude-code-check.txt"

              # Two-hop wrapper chain matching nixos.nix (makeShellWrapper + wrapProgram).
              mk_chain() {
                local dir="$PWD/$1"
                shift
                mkdir -p "$dir/bin"
                {
                  printf '#!%s\n' ${pkgs.runtimeShell}
                  printf '# %s\n' "$@"
                  printf 'exit 0\n'
                } >"$dir/bin/.claude-wrapped"
                chmod 755 "$dir/bin/.claude-wrapped"
                makeShellWrapper "$dir/bin/.claude-wrapped" "$dir/bin/claude" --set HOP1 1
                wrapProgram "$dir/bin/claude" --set HOP2 1
              }

              # 1. All literals in hop 2: passes and clears a stale report.
              mk_chain chained ${lib.escapeShellArgs literals}
              echo "stale" >"$report"
              ${lib.getExe websearchCheck} "$PWD/chained/bin/claude"
              if [ -e "$report" ]; then
                echo "FAIL: chained wrapper failed or kept stale report:" >&2
                cat "$report" >&2
                exit 1
              fi

              # 2. Missing literal in hop 2: leaves a report naming it.
              mk_chain missing ${lib.escapeShellArgs (lib.init literals)}
              ${lib.getExe websearchCheck} "$PWD/missing/bin/claude" 2>/dev/null
              if [ ! -f "$report" ] || [ "$(grep -F 'no longer contains:' "$report")" != ${lib.escapeShellArg "no longer contains: ${lib.last literals}"} ]; then
                echo "FAIL: missing literal in hop 2 was not reported as expected:" >&2
                cat "$report" >&2 || true
                exit 1
              fi

              # 3. Cyclic #! wrapper pair: terminates without hanging.
              mkdir -p cyclic/bin
              cat >cyclic/bin/a <<EOF
              #!${pkgs.runtimeShell}
              # $PWD/cyclic/bin/b
              # ${lib.escapeShellArg (builtins.elemAt literals 0)}
              exit 0
              EOF
              cat >cyclic/bin/b <<EOF
              #!${pkgs.runtimeShell}
              # $PWD/cyclic/bin/a
              # ${lib.escapeShellArg (builtins.elemAt literals 1)}
              # ${lib.escapeShellArg (builtins.elemAt literals 2)}
              exit 0
              EOF
              chmod 755 cyclic/bin/a cyclic/bin/b
              rm -f -- "$report"
              timeout 10 ${lib.getExe websearchCheck} "$PWD/cyclic/bin/a"
              if [ -e "$report" ]; then
                echo "FAIL: cyclic wrappers failed or left a report:" >&2
                cat "$report" >&2
                exit 1
              fi

              # 4. The user's settings.json does not reach the plugin tests.
              mk_chain settings ${lib.escapeShellArgs literals}
              cat >settings/bin/.claude-wrapped <<'EOF'
              #!${pkgs.runtimeShell}
              if [ -e "''${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" ]; then
                echo "read the user's settings.json"
                exit 1
              fi
              EOF
              printf '# %s\n' ${lib.escapeShellArgs literals} >>settings/bin/.claude-wrapped
              mkdir -p "$HOME/.claude"
              echo '{}' >"$HOME/.claude/settings.json"
              rm -f -- "$report"
              ${lib.getExe websearchCheck} "$PWD/settings/bin/claude"
              if [ -e "$report" ]; then
                echo "FAIL: the user's settings reached the plugin tests:" >&2
                cat "$report" >&2
                exit 1
              fi

              echo "ok: claude-code-websearch-check contract" >"$out"
            '';
      };
    };
}
