{
  lib,
  python3,
  runCommand,
}:
runCommand "cp-progress"
  {
    meta = {
      description = "Run cp with one progress line for the whole job";
      mainProgram = "cp-progress";
      platforms = lib.platforms.linux;
    };
  }
  ''
    install -d $out/bin
    { echo '#!${python3.interpreter} -IS'; cat ${./cp-progress.py}; } > $out/bin/cp-progress
    chmod 0755 $out/bin/cp-progress
  ''
