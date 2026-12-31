/*
  Check: the 1Password OTP reference resolves to a TOTP seed, or fails loudly
  (modules/apps/rclone/home.nix, activation entry configureRcloneConfig).

  That parsing decides between three outcomes on every activation of every
  shareCommon host, because modules/hosts/common/rclone-protondrive-1password.nix
  ships otpRef for all of them: render otp_secret_key, exit 1 and abort the whole
  Home Manager activation, or render a [protondrive] stanza with no otp_secret_key
  at all. Only the third is silent, and it is the one that produces a remote which
  cannot authenticate. Nothing executed the branch before this check: the sibling
  proton-drive-sync check covers the sync script, not the activation script.

  The activation text is parameterized entirely through shell variables assigned
  at its top, so it runs here unmodified. security.wrapperDir selects the op
  binary and programs.rclone.extended.package selects the rclone binary, so
  pointing both at stubs puts the parsing under test rather than 1Password or
  rclone. The op stub replays a scripted field value, and the rclone obscure
  stub is deterministic where the real one draws a random IV per call.

  Both credential sources are driven, not just the op:// one the check is named
  for. The entry assembles its credential fingerprint per source, from plaintext
  op read values on one side and the already-obscured secret values on the
  other, and only the digest, comparison and session-key graft below them are
  shared. With the sops assembly unexecuted, a defect confined to it grafted
  pre-rotation client_uid/client_access_token onto a post-rotation stanza with
  every op:// assertion still green.

  The activation entry is a raw DAG string, so unlike the sync script it never
  passes through writeShellApplication's shellcheck; the check lints all three
  rendered entries here.

  Runs under the build sandbox's private /tmp because xdg.configHome is pinned at
  eval time; the check creates that whole root itself and fails when it already
  exists, so an unsandboxed build cannot pass on stale state or write through a
  planted symlink.
*/
{
  lib,
  inputs,
  config,
  ...
}:
{
  perSystem =
    { pkgs, ... }:
    {
      checks."apps/rclone-protondrive-otp" =
        let
          root = "/tmp/rclone-protondrive-otp-check";

          opStub = pkgs.writeShellScriptBin "op" ''
            if [ "''${1:-}" != read ]; then
              echo "op stub: expected 'read', got: $*" >&2
              exit 1
            fi
            # Counted so the check can assert that a failing read short-circuits
            # the remaining three rather than waiting out four timeouts.
            if [ -n "''${OP_STUB_CALLS-}" ]; then
              printf '%s\n' "$*" >> "$OP_STUB_CALLS"
            fi
            # A locked desktop app, and equally the exit 124 of the timeout the
            # script wraps each read in.
            if [ -n "''${OP_STUB_FAIL-}" ]; then
              echo "op stub: vault is locked" >&2
              exit 1
            fi
            ref="''${3:-}"
            case "''${ref##*/}" in
              username) printf '%s' "''${OP_STUB_USERNAME-user@proton.me}" ;;
              password) printf '%s' "''${OP_STUB_PASSWORD-proton-password}" ;;
              "one-time password") printf '%s' "''${OP_STUB_OTP-}" ;;
              mailbox) printf '%s' "''${OP_STUB_MAILBOX-}" ;;
              *)
                echo "op stub: unknown reference: $ref" >&2
                exit 1
                ;;
            esac
          '';

          # The real obscure draws a fresh random IV per call, so its output
          # cannot be asserted on; this one is reversible by inspection.
          rcloneStub = pkgs.writeShellScriptBin "rclone" ''
            if [ "''${1:-}" != obscure ]; then
              echo "rclone stub: expected 'obscure', got: $*" >&2
              exit 1
            fi
            printf 'obscured:%s' "$(cat)"
          '';

          # protondriveSopsReady gates on an eval-time pathExists against
          # secretsRoot, while the file the sops arm sources at run time is the
          # osConfig secret path below, which the runner writes and rewrites.
          # The two are independent, so the fixture arms the branch without any
          # decryptable secret existing.
          sopsEnv = "${root}/protondrive-env";

          mkHm =
            {
              mailboxPasswordRef,
              authSource ? "onePassword",
              otpRef ? "op://check/protondrive/one-time password",
              secretsRoot ? ./proton-drive-check-fixtures/missing,
            }:
            inputs.home-manager.lib.homeManagerConfiguration {
              inherit pkgs;
              modules = [
                # The module declares a sops template for the r2 endpoint
                # unconditionally, so its options must exist even though
                # home.r2Secrets.enable is off here.
                inputs.sops-nix.homeManagerModules.sops
                config.flake.homeManagerModules.apps.rclone
                {
                  home = {
                    username = "hm-smoke";
                    homeDirectory = "${root}/home";
                    stateVersion = (lib.importJSON "${inputs.home-manager}/release.json").release;
                    enableNixpkgsReleaseCheck = false;
                  };
                  programs.home-manager.enable = true;
                  xdg.configHome = "${root}/config";
                }
              ];
              extraSpecialArgs = {
                # No secret exists at eval under the op:// source, and a present
                # one would additionally arm the gdrive and sops branches.
                inherit secretsRoot;
                osConfig = {
                  security.repoSecrets.enable = true;
                  # Selects "${security.wrapperDir}/op" as the op executable,
                  # which is the only seam the script offers for that binary.
                  programs._1password.enable = true;
                  security.wrapperDir = "${opStub}/bin";
                  # Inert under the op:// source: protondriveSopsReady tests
                  # authSource and the secretsRoot fixture before this path
                  # reaches the rendered script, so the op:// activation text is
                  # byte-identical with and without it.
                  sops.secrets."rclone/protondrive-env".path = sopsEnv;
                  programs.rclone.extended = {
                    enable = true;
                    package = rcloneStub;
                    protonDrive = {
                      enable = true;
                      inherit authSource;
                      onePassword = {
                        usernameRef = "op://check/protondrive/username";
                        passwordRef = "op://check/protondrive/password";
                        inherit otpRef;
                        inherit mailboxPasswordRef;
                      };
                    };
                  };
                };
              };
            };

          activation = (mkHm { mailboxPasswordRef = ""; }).config.home.activation.configureRcloneConfig.data;

          # A two-password account. Kept separate because the ref is what
          # decides between opting out and reading a field that must not be
          # blank, and that is exactly the distinction under test.
          mailboxActivation =
            (mkHm { mailboxPasswordRef = "op://check/protondrive/mailbox"; })
            .config.home.activation.configureRcloneConfig.data;

          # An account without 2FA. The empty ref is three decisions in the
          # entry, all skips: no op read, no case/base32 validation, no obscure,
          # so the stanza must render well-formed with no otp_secret_key. Only
          # the readiness half was covered, by eval in proton-drive-check.nix,
          # and the OTP arm has taken three rounds of fixes without this.
          noOtpActivation =
            (mkHm {
              mailboxPasswordRef = "";
              otpRef = "";
            }).config.home.activation.configureRcloneConfig.data;

          # The credential fingerprint that decides whether the backend's
          # session keys survive an activation is assembled per credential
          # source: the op:// arm digests the plaintext op read values, this one
          # the already-obscured values the secret carries. Only the shared
          # digest, comparison and graft below them were under test, so a defect
          # confined to this assembly left every existing assertion green.
          sopsActivation =
            (mkHm {
              mailboxPasswordRef = "";
              authSource = "sops";
              secretsRoot = ./proton-drive-check-fixtures;
            }).config.home.activation.configureRcloneConfig.data;

          # RFC 4226 R6 puts the shared secret at 128 bits; this is the 160-bit
          # base32 shape Proton issues.
          seed = "MFRGGZDFMZTWQ2LKNNWG23TPOBYXE43U";
        in
        pkgs.runCommand "rclone-protondrive-otp-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = [
              pkgs.coreutils
              pkgs.shellcheck
            ];
          }
          (
            ''
              check_root=${lib.escapeShellArg root}
              rendered=${lib.escapeShellArg "${root}/config/rclone/rclone.conf"}
              seed=${lib.escapeShellArg seed}
              sops_env=${lib.escapeShellArg sopsEnv}
              activation=${pkgs.writeText "activation.sh" activation}
              mailbox_activation=${pkgs.writeText "activation-mailbox.sh" mailboxActivation}
              sops_activation=${pkgs.writeText "activation-sops.sh" sopsActivation}
              no_otp_activation=${pkgs.writeText "activation-no-otp.sh" noOtpActivation}

            ''
            + builtins.readFile ../../../tests/rclone-protondrive-otp/run.sh
          );
    };
}
