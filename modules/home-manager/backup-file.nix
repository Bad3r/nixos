let
  backupFile =
    pkgs:
    pkgs.writeShellApplication {
      name = "home-manager-backup-file";
      runtimeInputs = [ pkgs.coreutils ];
      text = builtins.readFile ./_backup-file.sh;
    };
in
{
  flake.nixosModules.base =
    { lib, pkgs, ... }:
    {
      # `backupFileExtension` stops the activation when an older backup exists.
      home-manager.backupCommand = lib.getExe (backupFile pkgs);
    };

  perSystem =
    { lib, pkgs, ... }:
    {
      checks."home/backup-file" =
        pkgs.runCommandLocal "home-backup-file-check" { passthru.runtimeCheck = true; }
          (
            ''
              backup_file=${lib.getExe (backupFile pkgs)}

            ''
            + builtins.readFile ../../tests/backup-file/run.sh
          );
    };
}
