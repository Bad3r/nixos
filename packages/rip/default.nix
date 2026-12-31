{
  coreutils,
  gawk,
  gnugrep,
  trash-cli,
  writeShellApplication,
}:

writeShellApplication {
  name = "rip";
  runtimeInputs = [
    coreutils
    gawk
    gnugrep
    trash-cli
  ];
  text = builtins.readFile ./rip.sh;
}
