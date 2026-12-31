{ pkgs }:
pkgs.writeShellApplication {
  name = "git-mirror-sync-repo";
  runtimeInputs = with pkgs; [
    git
    coreutils
    findutils
    gawk
    psmisc
    util-linux
    python3
  ];
  text = ''
    recover_update=${./_mirror-recover-update.py}
    check_local_files=${./_mirror-check-local-files.py}

  ''
  + builtins.readFile ./_mirror-root-guard.sh
  + (builtins.readFile ./_mirror-sync-repo.sh);
}
