# The flake.lock-pinned Claude Code with this repository's binary patches, for nixos.nix and
# .github/actions/claude-code. A patch that no longer fits leaves that part stock and is named in
# nix-support/unpatched, which fails the claude-code/patched-package check.
{ pkgs, claude-code }:
let
  # Code Mode stops a REPL script that computes this long without a pause; upstream hardcodes
  # 30000.
  wallClockMs = 60000;
in
claude-code.overrideAttrs (old: {
  nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.python3 ];
  # Before the fixup phase wraps the binary. The package's own install check then starts it.
  postInstall = (old.postInstall or "") + ''
    patchClaude() {
      local name=$1 status=0
      shift
      python3 -I "$1" "$out/bin/claude" patched "''${@:2}" || status=$?
      if [ -s patched ]; then
        install -m755 patched "$out/bin/claude"
      fi
      rm -f patched
      if [ "$status" != 0 ]; then
        echo "warning: claude-code: $name is not fully patched (exit $status)" >&2
        mkdir -p "$out/nix-support"
        echo "$name" >>"$out/nix-support/unpatched"
      fi
    }
    patchClaude "REPL wall clock" ${./repl-wall-clock.py} ${toString wallClockMs}
    patchClaude "telemetry gates" ${./telemetry-gates.py}
  '';
})
