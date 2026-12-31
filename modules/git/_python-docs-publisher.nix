{
  lib,
  pkgs,
  pythonDocs,
  mirrorRoot,
  stampName,
}:

pkgs.writeShellApplication {
  name = "git-mirror-publish-python-docs";
  runtimeInputs = with pkgs; [
    coreutils
    curl
    findutils
    git
    gnugrep
    gnused
    gnutar
    util-linux
  ];
  text = ''
    repo_path=${lib.escapeShellArg pythonDocs.repoPath}
    output_root=${lib.escapeShellArg pythonDocs.outputRoot}
    version_url=${lib.escapeShellArg pythonDocs.versionUrl}
    max_revisions=${lib.escapeShellArg (toString pythonDocs.maxRevisions)}
    lock_file=${lib.escapeShellArg pythonDocs.lockPath}
    mirror_root=${lib.escapeShellArg mirrorRoot}
    stamp_name=${lib.escapeShellArg stampName}

  ''
  + builtins.readFile ./_mirror-root-guard.sh
  + (builtins.readFile ./_python-docs-publisher.sh);
}
