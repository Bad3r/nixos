{
  lib,
  pkgs,
  firefoxDocs,
  mirrorRoot,
  stampName,
}:

pkgs.writeShellApplication {
  name = "git-mirror-build-firefox-docs";
  runtimeInputs = with pkgs; [
    bash
    binutils
    coreutils
    findutils
    git
    gnugrep
    gnused
    nodejs
    patch
    python3
    util-linux
    which
  ];
  text = ''
    repo_path=${lib.escapeShellArg firefoxDocs.repoPath}
    output_root=${lib.escapeShellArg firefoxDocs.outputRoot}
    format_name=${lib.escapeShellArg firefoxDocs.format}
    max_revisions=${lib.escapeShellArg (toString firefoxDocs.maxRevisions)}
    lock_file=${lib.escapeShellArg firefoxDocs.lockPath}
    mirror_root=${lib.escapeShellArg mirrorRoot}
    stamp_name=${lib.escapeShellArg stampName}
    linkcheck=${lib.boolToString firefoxDocs.linkcheck}
    archive=${lib.boolToString firefoxDocs.archive}
    disable_warnings_check=${lib.boolToString firefoxDocs.disableWarningsCheck}
    verbose=${lib.boolToString firefoxDocs.verbose}
    no_autodoc=${lib.boolToString firefoxDocs.noAutodoc}
    jobs=${lib.optionalString (firefoxDocs.jobs != null) (toString firefoxDocs.jobs)}
    docs_path=${lib.optionalString (firefoxDocs.path != null) (lib.escapeShellArg firefoxDocs.path)}
    build_inputs=${
      lib.escapeShellArg (
        builtins.toJSON {
          inherit (firefoxDocs)
            archive
            disableWarningsCheck
            format
            jobs
            linkcheck
            noAutodoc
            path
            verbose
            ;
        }
      )
    }

  ''
  + builtins.readFile ./_mirror-root-guard.sh
  + (builtins.readFile ./_firefox-docs-builder.sh);
}
